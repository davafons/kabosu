"""Text breakdown of a folded-stacks profile (root;...;leaf weight per line).

  python3 bench/lib/profile_summary.py profile.folded [--threads profile.threads.folded]

Prints self time by group, the 15 hottest functions, and an inclusive tree
with interpreter and binding plumbing removed. With --threads it adds, per
thread, the split between running Rust without the GVL, running under the
GVL, waiting for the GVL and other waiting.

Frames are expected to carry their library as a suffix unless they come from
the extension (`vm_exec_core [ruby]`), as samply_fold.py writes them.
"""

import collections
import re
import sys

GROUPS = [
    ("sudachi.rs analysis", re.compile(r"^(sudachi::|nom::|unicode_normalization::|aho_corasick::|yada::|regex|fancy_regex::|memchr::|serde)")),
    ("kabosu extension", re.compile(r"^kabosu::")),
    ("magnus + rb-sys", re.compile(r"^(magnus::|rb_sys::)")),
]
RUST_RUNTIME = re.compile(r"^(&|\*|\[|\()*(core::|alloc::|std::|hashbrown::|__rust|__rdl|u8|u16|u32|usize|str|char|bool|T\b)")
LIBC = re.compile(r"\[(libc\.so[^\]]*|ld-linux[^\]]*|libm[^\]]*|libsystem[^\]]*|\[vdso\]|libpthread[^\]]*)\]$")
RUBY = re.compile(r"\[(ruby|libruby[^\]]*)\]$")
# Frames nearly every stack passes through. Removed from the tree so that the
# functions doing the work become siblings.
PLUMBING = re.compile(
    r"^(magnus::|std::|core::|alloc::|rb_sys::|_start|_+libc_start|main |rb_main|ruby_|rb_ec_|rb_iseq_eval|rb_vm_exec"
    r"|vm_|rb_yield|rb_ary_each|rb_ensure|rb_protect|rb_nogvl|rb_thread_call_without_gvl|rb_funcall|rb_call|invoke_"
    r"|rb_block_call|rb_proc_call|proc_call|thread_start|thread_do_start|call_thread_start|start_thread|clone3|__clone"
    r"|rb_vm_invoke|rb_threadptr_execute_interrupts|rb_postponed_job_flush|kabosu::init::|kabosu::nogvl::"
    r"|rb_int_dotimes|int_dotimes|rb_eval|eval_|load_|rb_load|rb_require|require_|rb_f_require|thread 0|thread \d+$|0x"
    r"|\?\?|fun_)"
)
GVL_WAIT = re.compile(r"(thread_sched_to_running|thread_sched_wait_running|blocking_region_end|rb_thread_schedule|thread_sched_yield|gvl_|rb_gvl)")
NOGVL = re.compile(r"^(rb_nogvl|rb_thread_call_without_gvl|kabosu::nogvl::run_without_gvl)")


def group_of(frames):
    """Group of a stack's leaf. Rust runtime code and the allocator calls made
    from Rust are charged to themselves only when no owner can be named."""
    leaf = frames[-1]
    if LIBC.search(leaf):
        return "allocator + libc"
    if RUBY.search(leaf):
        return "Ruby VM + GC"
    for name in reversed(frames):
        for label, pattern in GROUPS:
            if pattern.search(name):
                return label
        if not RUST_RUNTIME.search(name):
            break
    return "Ruby VM + GC" if "[" in leaf else "other"


def read(path):
    stacks = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            stack, _, weight = line.rstrip("\n").rpartition(" ")
            stacks.append((stack.split(";"), float(weight)))
    return stacks


def pct(value, total):
    return "%5.1f%%" % (100.0 * value / total if total else 0)


def summary(stacks):
    total = sum(w for _, w in stacks)
    groups, self_time = collections.Counter(), collections.Counter()
    for frames, weight in stacks:
        group = group_of(frames)
        groups[group] += weight
        self_time[(frames[-1], group)] += weight

    print("\nSelf time by group")
    for name, weight in groups.most_common():
        print("  %s  %s" % (pct(weight, total), name))
    print("\nTop 15 functions by self time")
    for (name, group), weight in self_time.most_common(15):
        print("  %s  %-100s  %s" % (pct(weight, total), name[:100], group))

    # Inclusive tree over the stacks with plumbing removed.
    tree = {}
    for frames, weight in stacks:
        node = tree
        for name in (f for f in frames if not PLUMBING.search(f)):
            child = node.setdefault(name, [0.0, {}])
            child[0] += weight
            node = child[1]

    print("\nInclusive tree (interpreter and binding plumbing removed; single-child chains collapsed)")

    def walk(node, depth):
        for name, (weight, children) in sorted(node.items(), key=lambda kv: -kv[1][0]):
            if weight < 0.012 * total:
                continue
            # Collapse a chain of wrappers into "first -> last".
            last = name
            while children:
                best_name, (best_weight, best_children) = max(children.items(), key=lambda kv: kv[1][0])
                if best_weight < 0.97 * weight:
                    break
                last, children = best_name, best_children
            shown = name if last == name else "%s -> %s" % (name, last)
            print("  %s  %s%s" % (pct(weight, total), "  " * depth, shown[:150]))
            if depth < 3:
                walk(children, depth + 1)

    walk(tree, 0)


KINDS = ["Rust, GVL released", "under the GVL", "GVL hand-off (on-CPU)", "off-CPU"]


def threads(path):
    """Per thread: where its wall time went. Worker threads are pooled, since a
    benchmark may create a fresh set for every pass."""
    per = collections.defaultdict(collections.Counter)
    for frames, weight in read(path):
        thread, state, rest = frames[0], frames[1], frames[2:]
        if state == "off-cpu":
            kind = "off-CPU"
        elif any(GVL_WAIT.search(f) for f in rest):
            kind = "GVL hand-off (on-CPU)"
        elif any(NOGVL.search(f) for f in rest):
            kind = "Rust, GVL released"
        else:
            kind = "under the GVL"
        per[thread][kind] += weight

    rows = collections.OrderedDict()
    workers = 0
    for thread in sorted(per, key=lambda t: int(re.search(r"\d+", t).group())):
        if "(main)" in thread:
            rows[thread] = per[thread]
        elif per[thread]["Rust, GVL released"] + per[thread]["under the GVL"] < 0.02 * sum(per[thread].values()):
            rows.setdefault("idle threads (timer)", collections.Counter()).update(per[thread])
        else:
            workers += 1
            rows.setdefault("workers", collections.Counter()).update(per[thread])
    if "workers" in rows:
        rows["%d worker threads, pooled" % workers] = rows.pop("workers")

    print("\nPer thread: share of wall time, seconds in brackets")
    print("  Rust, GVL released    = on-CPU inside the extension's no-GVL region (sudachi.rs analysis + building results)")
    print("  under the GVL         = on-CPU in the Ruby VM, GC, finalizers and extension glue")
    print("  GVL hand-off (on-CPU) = on-CPU in Ruby's thread scheduler, giving up or taking the GVL")
    print("  off-CPU               = not running: for a worker, almost all of it is waiting to get the GVL back")
    print("                          (samply records no stacks for off-CPU time without context-switch events)")
    print("  %-28s %s" % ("", "  ".join("%-22s" % k for k in KINDS)))
    for name, counts in rows.items():
        wall = sum(counts.values())
        print("  %-28s %s" % (name, "  ".join("%s [%7.2fs]     " % (pct(counts[k], wall), counts[k] / 1e6) for k in KINDS)))


def main():
    args = sys.argv[1:]
    thread_file = None
    if "--threads" in args:
        at = args.index("--threads")
        thread_file = args[at + 1]
        del args[at:at + 2]
    stacks = read(args[0])
    print("%s: %.2f s on CPU in %d distinct stacks" % (args[0].split("/")[-1], sum(w for _, w in stacks) / 1e6, len(stacks))
          if any(w > 1000 for _, w in stacks) else "%s: %d samples" % (args[0].split("/")[-1], sum(w for _, w in stacks)))
    summary(stacks)
    if thread_file:
        threads(thread_file)


if __name__ == "__main__":
    main()
