//! Kiita (`cattworks/kiita-nano`, `cattworks/kiita-2b`): Cohere Transcribe 2
//! with a decoder LoRA trained to read custom terms placed after
//! `<|startofcontext|>`. Its GGUF (`stt.variant` `kiita-nano` or `kiita-2b`)
//! sets `stt.cohere_v2.prompt.context_token_id`, so the fork's transcribe.cpp
//! advertises a context prompt and puts the vocabulary there; the released
//! Cohere Transcribe 2 checkpoints take none. FORK.md, "Kiita", says how the
//! GGUF is built and imported.

use crate::transcription::models::GgufArtifact;

/// How much of the vocabulary a Kiita prompt carries, in characters. Kiita
/// was trained on up to 60 terms in 256 tokens (`kiita_config.json`), and
/// transcribe.cpp keeps the first 256 tokens of a longer prompt; 400
/// characters of comma-joined terms stay under that for Latin-script terms.
pub(crate) const PROMPT_CHARS: usize = 400;

/// Whether `artifact` is a Kiita GGUF, which reads the vocabulary as its
/// context prompt.
pub(crate) fn reads_context(artifact: &GgufArtifact) -> bool {
    artifact.architecture == "cohere_v2" && artifact.variant.starts_with("kiita")
}

#[cfg(test)]
mod tests {
    use crate::dictation::vocabulary::VocabularyEntry;
    use crate::transcription::models::{
        ModelDefinition, ModelRuntime, TranscriptionModelId, VocabularyUse, definition,
    };

    fn entries(count: usize) -> Vec<VocabularyEntry> {
        (0..count)
            .map(|index| VocabularyEntry {
                term: format!("Term{index}"),
                sounds_like: Vec::new(),
            })
            .collect()
    }

    fn with_variant(variant: &'static str) -> ModelDefinition {
        let mut model = (*definition(TranscriptionModelId::CohereTranscribe2Nano)).clone();
        let ModelRuntime::Gguf(artifact) = &mut model.runtime else {
            unreachable!("Cohere Transcribe 2 Nano is a GGUF model")
        };
        artifact.to_mut().variant = variant.into();
        model
    }

    #[test]
    fn only_kiita_reads_the_vocabulary_as_a_prompt() {
        let list = entries(100);
        let cohere = with_variant("cohere-transcribe-2.0-nano");
        assert_eq!(cohere.vocabulary_use(), VocabularyUse::None);
        assert_eq!(cohere.vocabulary_terms_read(&list), 0);

        let kiita = with_variant("kiita-nano");
        assert_eq!(kiita.vocabulary_use(), VocabularyUse::Prompt);
        let read = kiita.vocabulary_terms_read(&list);
        assert!(read > 0 && read < list.len());
        // "Term0, Term1, ..." up to the character budget.
        let chars: usize = list[..read]
            .iter()
            .map(|entry| entry.term.len() + 2)
            .sum::<usize>()
            - 2;
        assert!(chars <= super::PROMPT_CHARS);
    }
}
