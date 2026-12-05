"""Turn a samply profile into folded stacks.

  python3 bench/lib/samply_fold.py profile.json.gz OUT_PREFIX [process-name]

Needs the symbol sidecar that `samply record --unstable-presymbolicate` writes
next to the profile (profile.json.syms.json). The sidecar has no inlining
information, so addresses inside the extension are resolved again with
llvm-addr2line (or addr2line) against the extension's debug info, when one of
them is installed and the extension was built with debug symbols. Writes, for the threads of the
profiled process (default: ruby):

  OUT_PREFIX.folded          on-CPU time, all threads merged
  OUT_PREFIX.threads.folded  the same per thread (`thread N;on-cpu;...`), plus
                             one `thread N;off-cpu` line per thread

Weights are microseconds. Frames outside the extension carry their library as
a suffix (`vm_exec_core [ruby]`, `malloc [libc.so.6]`), which is what
profile_summary.py groups by. Inlined functions appear as their own frames.

samply samples a thread as it uses CPU time, so each sample's
`threadCPUDelta` is charged to its stack. Whatever wall time between two
samples is not CPU time was spent off-CPU; samply records no stack for that
(it would need context-switch events), so it is kept as one number per thread.
"""

import bisect
import collections
import gzip
import json
import os
import re
import shutil
import subprocess
import sys

GENERICS = re.compile(r"(?<=[\w:])<[^<>]*>")
IMPL = re.compile(r"<([^<>]*?)(?: as [^<>]*)?>")
# `<T as some::Trait>::f`: the type is only a parameter, so keep the trait.
IMPL_OF_PARAM = re.compile(r"<[A-Z] as ([^<>]*)>")
EXTENSION = re.compile(r"^kabosu\.(so|bundle|dll)$")


def strip_generics(name):
    """`<Vec<T> as Drop>::drop` -> `Vec::drop`, `Foo::bar<T>` -> `Foo::bar`."""
    previous = None
    while previous != name:
        previous = name
        name = GENERICS.sub("", name)
        name = IMPL_OF_PARAM.sub(r"\1", name)
        name = IMPL.sub(r"\1", name)
    return name


ESCAPES = {"$LT$": "<", "$GT$": ">", "$LP$": "(", "$RP$": ")", "$C$": ",", "$u20$": " ", "$u7b$": "{", "$u7d$": "}",
           "$RF$": "&", "$BP$": "*", "$u5b$": "[", "$u5d$": "]", "$u27$": "'", "$u3b$": ";", "$u2b$": "+", "$u21$": "!"}
ESCAPE = re.compile("|".join(re.escape(k) for k in ESCAPES))
HASH = re.compile(r"::h[0-9a-f]{16}$")


def clean_rust(name):
    """Finish what addr2line -C leaves of a legacy-mangled Rust name."""
    name = HASH.sub("", name)
    if "$" in name:
        name = ESCAPE.sub(lambda m: ESCAPES[m.group()], name).replace("..", "::")
        name = name[1:] if name.startswith("_<") else name
    return name


def inline_chains(binary, addresses):
    """address -> function names, outermost first, from the binary's debug info."""
    tool = shutil.which("llvm-addr2line") or shutil.which("addr2line")
    if not tool or not binary or not os.path.exists(binary) or not addresses:
        return {}
    out = subprocess.run([tool, "-e", binary, "-f", "-i", "-C", "-a"], input="".join("0x%x\n" % a for a in addresses),
                         capture_output=True, text=True).stdout.split("\n")
    chains, current, i = {}, None, 0
    while i < len(out):
        line = out[i]
        if line.startswith("0x"):
            current = chains.setdefault(int(line, 16), [])
            i += 1
        elif current is not None and i + 1 < len(out):
            if line and line != "??":
                current.insert(0, clean_rust(line))
            i += 2  # function line, then file:line
        else:
            i += 1
    return {address: chain for address, chain in chains.items() if chain}


class Symbols:
    """Address -> function name, from samply's sidecar."""

    def __init__(self, path):
        with open(path, encoding="utf-8") as fh:
            sidecar = json.load(fh)
        self.strings = sidecar["string_table"]
        self.libs = {}
        for lib in sidecar["data"]:
            table = lib["symbol_table"]
            self.libs[lib["debug_name"]] = (dict(map(tuple, lib["known_addresses"])), table, [e["rva"] for e in table])

    def lookup(self, lib, address):
        known, table, starts = self.libs.get(lib, ({}, [], []))
        index = known.get(address)
        if index is None:
            # Not an address the sidecar saw: fall back to the enclosing symbol.
            at = bisect.bisect_right(starts, address) - 1
            if at < 0 or address >= table[at]["rva"] + table[at]["size"]:
                return None
            return [self.strings[table[at]["symbol"]]]
        entry = table[index]
        return [self.strings[table[index]["symbol"]]]


def main():
    profile_path, prefix = sys.argv[1], sys.argv[2]
    process = sys.argv[3] if len(sys.argv) > 3 else "ruby"
    with gzip.open(profile_path) as fh:
        profile = json.load(fh)
    symbols = Symbols(re.sub(r"\.json(\.gz)?$", ".json.syms.json", profile_path))
    libs = [lib["name"] for lib in profile["libs"]]
    targets = [t for t in profile["threads"] if t.get("processName") == process]

    # Inline expansion for the extension's frames.
    inlines = {}
    for index, lib in enumerate(profile["libs"]):
        if not EXTENSION.match(lib["name"]):
            continue
        addresses = set()
        for thread in targets:
            frames, funcs, resources = thread["frameTable"], thread["funcTable"], thread["resourceTable"]
            for frame in range(frames["length"]):
                resource = funcs["resource"][frames["func"][frame]]
                if resource >= 0 and resources["lib"][resource] == index:
                    addresses.add(frames["address"][frame])
        inlines[lib["name"]] = inline_chains(lib.get("debugPath") or lib.get("path"), sorted(addresses))

    on_cpu, by_thread = collections.Counter(), collections.Counter()
    for number, thread in enumerate(targets):
        strings = thread["stringArray"]
        frames, funcs, resources = thread["frameTable"], thread["funcTable"], thread["resourceTable"]
        stacks, samples = thread["stackTable"], thread["samples"]
        label = "thread %d%s" % (number, " (main)" if thread.get("isMainThread") else "")

        frame_names = {}

        def names_of(frame):
            if frame not in frame_names:
                func = frames["func"][frame]
                resource = funcs["resource"][func]
                lib = libs[resources["lib"][resource]] if resource >= 0 and resources["lib"][resource] is not None else None
                address = frames["address"][frame]
                found = inlines.get(lib, {}).get(address) or (symbols.lookup(lib, address) if lib else None)
                found = found or [strings[funcs["name"][func]]]
                suffix = "" if lib is None or EXTENSION.match(lib) else " [%s]" % lib
                frame_names[frame] = [strip_generics(n) + suffix for n in found]
            return frame_names[frame]

        stack_names = {}

        def names_of_stack(stack):
            chain = []
            while stack is not None and stack not in stack_names:
                chain.append(stack)
                stack = stacks["prefix"][stack]
            base = stack_names[stack] if stack is not None else ()
            for s in reversed(chain):
                base = base + tuple(names_of(stacks["frame"][s]))
                stack_names[s] = base
            return base

        times, cpu = samples["time"], samples.get("threadCPUDelta")
        for i in range(1, samples["length"]):
            wall = (times[i] - times[i - 1]) * 1000.0
            running = min(float(cpu[i] or 0), wall) if cpu else wall
            if wall - running >= 1:
                by_thread[(label, "off-cpu")] += wall - running
            stack = samples["stack"][i]
            if stack is None or running < 1:
                continue
            names = names_of_stack(stack)
            on_cpu[names] += running
            by_thread[(label, "on-cpu") + names] += running

    for suffix, counter in ((".folded", on_cpu), (".threads.folded", by_thread)):
        with open(prefix + suffix, "w", encoding="utf-8") as fh:
            for stack, weight in counter.most_common():
                fh.write("%s %d\n" % (";".join(stack), round(weight)))
    print("wrote %s{.folded,.threads.folded}" % os.path.basename(prefix), file=sys.stderr)


if __name__ == "__main__":
    main()
