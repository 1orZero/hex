//! Qwen's recognition settings, shared by its three models: the language,
//! filler removal (the streaming model only), the super words, and a
//! precompiled vocabulary ID. Saved with the service (`store`).

use std::collections::HashSet;

pub const MAX_SUPER_WORDS: usize = 50;
/// A super word's weight in `parameters.vocabulary`; the dictionary's own words weigh 5.
pub(super) const SUPER_WEIGHT: u64 = 50;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Language {
    #[default]
    Auto,
    Zh,
    Yue,
    En,
}

impl Language {
    pub const ALL: [Language; 4] = [Self::Auto, Self::Zh, Self::Yue, Self::En];

    pub fn title(self) -> &'static str {
        match self {
            Self::Auto => "自動",
            Self::Zh => "國語",
            Self::Yue => "粵語",
            Self::En => "英文",
        }
    }

    /// The code Qwen3-ASR-Flash's `asr_options.language` takes; none for auto.
    pub(super) fn id(self) -> Option<&'static str> {
        match self {
            Self::Auto => None,
            Self::Zh => Some("zh"),
            Self::Yue => Some("yue"),
            Self::En => Some("en"),
        }
    }

    pub(super) fn from_id(id: &str) -> Option<Self> {
        match id {
            "auto" => Some(Self::Auto),
            "zh" => Some(Self::Zh),
            "yue" => Some(Self::Yue),
            "en" => Some(Self::En),
            _ => None,
        }
    }

    /// The code the Qwen-Audio models' `parameters.language_hints` take; they have none for
    /// Cantonese.
    pub(super) fn stream_hint(self) -> Option<&'static str> {
        match self {
            Self::Zh => Some("zh"),
            Self::En => Some("en"),
            Self::Auto | Self::Yue => None,
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Settings {
    pub language: Language,
    pub disfluency_removal: bool,
    pub super_words: String,
    pub vocabulary_id: String,
}

impl Settings {
    /// The typed super words: split on , ， 、 and newlines, trimmed, case-insensitive
    /// duplicates dropped, the first [`MAX_SUPER_WORDS`] in order.
    pub fn super_words(&self) -> Vec<String> {
        let mut seen = HashSet::new();
        self.super_words
            .split([',', '，', '、', '\n', '\r'])
            .map(str::trim)
            .filter(|word| !word.is_empty() && seen.insert(word.to_lowercase()))
            .take(MAX_SUPER_WORDS)
            .map(str::to_owned)
            .collect()
    }

    /// The trimmed ID, or None when blank.
    pub(super) fn vocabulary_id(&self) -> Option<&str> {
        let id = self.vocabulary_id.trim();
        (!id.is_empty()).then_some(id)
    }
}

/// The super words first, then `vocabulary`; trimmed, blank and case-insensitive duplicates
/// dropped.
pub(super) fn words(settings: &Settings, vocabulary: &[String]) -> Vec<String> {
    let mut seen = HashSet::new();
    settings
        .super_words()
        .into_iter()
        .chain(vocabulary.iter().map(|word| word.trim().to_owned()))
        .filter(|word| !word.is_empty() && seen.insert(word.to_lowercase()))
        .collect()
}

/// How many words the super words and the dictionary make together (before the request limits
/// of 64 characters a word and 2,000 words), for the panel's 字典 row.
pub fn word_count(settings: &Settings, vocabulary: &[String]) -> usize {
    words(settings, vocabulary).len()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn typed(text: &str) -> Settings {
        Settings {
            super_words: text.to_owned(),
            ..Settings::default()
        }
    }

    #[test]
    fn super_words_split_on_every_separator_and_keep_the_first_fifty() {
        assert_eq!(
            typed("qa-甲, qa-乙，qa-丙、qa-丁\nQA-甲").super_words(),
            ["qa-甲", "qa-乙", "qa-丙", "qa-丁"]
        );
        let many = (0..55)
            .map(|index| format!("qa-{index}"))
            .collect::<Vec<_>>()
            .join(",");
        let kept = typed(&many).super_words();
        assert_eq!(kept.len(), MAX_SUPER_WORDS);
        assert_eq!(kept.last().map(String::as_str), Some("qa-49"));
    }

    #[test]
    fn a_blank_vocabulary_id_is_none() {
        let id = |text: &str| {
            Settings {
                vocabulary_id: text.to_owned(),
                ..Settings::default()
            }
            .vocabulary_id()
            .map(str::to_owned)
        };
        assert_eq!(id("  "), None);
        assert_eq!(id(" vocab-qa ").as_deref(), Some("vocab-qa"));
    }

    #[test]
    fn words_put_the_super_words_first_without_duplicates() {
        let settings = typed("qa-甲, Dropline");
        let vocabulary = ["dropline", " qa-乙 ", "", "QA-甲"].map(String::from);
        assert_eq!(
            words(&settings, &vocabulary),
            ["qa-甲", "Dropline", "qa-乙"]
        );
        assert_eq!(word_count(&settings, &vocabulary), 3);
        assert_eq!(word_count(&Settings::default(), &[]), 0);
    }

    #[test]
    fn languages_map_to_each_models_field() {
        let hints = Language::ALL.map(Language::stream_hint);
        assert_eq!(hints, [None, Some("zh"), None, Some("en")]);
        assert_eq!(
            Language::ALL.map(Language::id),
            [None, Some("zh"), Some("yue"), Some("en")]
        );
        assert_eq!(Language::from_id("auto"), Some(Language::Auto));
        assert_eq!(Language::from_id("yue"), Some(Language::Yue));
        assert_eq!(Language::from_id("qa-xx"), None);
        assert_eq!(
            Language::ALL.map(Language::title),
            ["自動", "國語", "粵語", "英文"]
        );
    }
}
