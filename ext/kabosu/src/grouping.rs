use std::ops::Range;

use sudachi::analysis::morpheme::Morpheme;

use crate::dictionary::Dict;
use crate::morpheme_list::Analysis;

/// Groups a list into jpdb-style chips: a content word plus the inflectional
/// suffixes and auxiliaries that cling to it. Returns the index range of each
/// group; together the ranges cover the list in order.
pub(crate) fn group_ranges(list: &Analysis) -> Vec<Range<usize>> {
    let mut groups: Vec<Range<usize>> = Vec::with_capacity(list.len());

    for index in 0..list.len() {
        if let Some(group) = groups.last_mut() {
            let head = list.get(group.start);
            let prev = list.get(index - 1);
            if is_content_word(&head) && extends_group(&list.get(index), &prev) {
                group.end = index + 1;
                continue;
            }
        }
        groups.push(index..index + 1);
    }

    groups
}

fn pos<'a>(m: &'a Morpheme<'_, Dict>, level: usize) -> Option<&'a str> {
    m.part_of_speech().get(level).map(String::as_str)
}

fn is_content_word(m: &Morpheme<'_, Dict>) -> bool {
    !matches!(
        pos(m, 0),
        Some("助詞" | "助動詞" | "補助記号" | "記号" | "空白")
    )
}

fn extends_group(m: &Morpheme<'_, Dict>, prev: &Morpheme<'_, Dict>) -> bool {
    match pos(m, 0) {
        Some("助動詞") => true,
        Some("助詞") => {
            if is_clause_boundary(m) {
                return false;
            }
            match pos(m, 1) {
                Some("接続助詞") => true,
                // 副助詞 clings to a preceding verb/adjective (e.g. たり/だり)
                Some("副助詞") => matches!(pos(prev, 0), Some("動詞" | "形容詞" | "形状詞")),
                _ => false,
            }
        }
        // te-form auxiliary chain: て/で + いる/ある/くる/etc. Compound verbs
        // (V+V) are deliberately left apart: the caller looks those up itself.
        Some("動詞") => {
            pos(m, 1) == Some("非自立可能")
                && pos(prev, 0) == Some("助詞")
                && matches!(&*prev.surface(), "て" | "で")
        }
        _ => false,
    }
}

/// Whether a particle starts a new clause rather than attaching to the word
/// before it.
fn is_clause_boundary(particle: &Morpheme<'_, Dict>) -> bool {
    let surface = particle.surface();
    matches!(
        &*surface,
        "ながら"
            | "たら"
            | "ば"
            | "と"
            | "のに"
            | "から"
            | "ので"
            | "けれど"
            | "けど"
            | "つつ"
            | "なり"
            | "や"
            | "か"
            | "かどうか"
            | "とも"
    )
    // contrastive が (接続助詞) is a boundary, unlike subject が (格助詞)
        || (pos(particle, 1) == Some("接続助詞") && &*surface == "が")
}
