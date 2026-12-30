//! Built-in and user-imported local sound cue cache and atomic file store.

use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;

use audio::cues::{
    CueDecodeError, MAX_CUE_DURATION_SECS, MAX_CUE_FILE_BYTES, SoundCueKind, decode_cue_bytes,
};

use crate::SessionError;
use crate::settings::secrets::write_atomic_0600;

/// Returns the app-managed directory storing imported custom sound cue files.
pub fn sound_cues_dir(store_path: &Path) -> PathBuf {
    store_path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."))
        .join("sound_cues")
}

/// Validates that a persisted custom cue filename is a single safe path segment.
pub fn is_safe_cue_filename(name: &str) -> bool {
    if name.is_empty()
        || name.contains('/')
        || name.contains('\\')
        || name.contains('\0')
        || name.contains("..")
    {
        return false;
    }
    let mut components = Path::new(name).components();
    matches!(components.next(), Some(Component::Normal(_))) && components.next().is_none()
}

/// Compact compressed built-in sound cues plus an on-demand decoded PCM cache.
///
/// Built-in Ogg Opus payloads (~75 KiB total) stay resident across `DeepSleep`,
/// while decoded stereo `f32` PCM (~3 MiB for all 13 built-ins, up to ~25 MiB for
/// custom cues) is materialized lazily on playback and evicted on `DeepSleep` or
/// when sound cues are disabled.
#[derive(Default)]
pub struct SoundCueStore {
    builtin_bytes: HashMap<SoundCueKind, Arc<[u8]>>,
    decoded: HashMap<SoundCueKind, Arc<[f32]>>,
    source_generations: HashMap<SoundCueKind, u64>,
}

impl SoundCueStore {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn set_builtin_bytes(&mut self, kind: SoundCueKind, bytes: Arc<[u8]>) {
        self.builtin_bytes.insert(kind, bytes);
        self.invalidate_source(kind);
    }

    pub fn builtin_bytes(&self, kind: SoundCueKind) -> Option<Arc<[u8]>> {
        self.builtin_bytes.get(&kind).cloned()
    }

    pub fn get_cached(&self, kind: SoundCueKind) -> Option<Arc<[f32]>> {
        self.decoded.get(&kind).cloned()
    }

    pub fn put_cached(&mut self, kind: SoundCueKind, samples: Arc<[f32]>) {
        self.decoded.insert(kind, samples);
    }

    pub fn invalidate_source(&mut self, kind: SoundCueKind) {
        self.decoded.remove(&kind);
        let generation = self.source_generations.entry(kind).or_insert(0);
        *generation = generation.wrapping_add(1);
    }

    pub fn invalidate_all_sources(&mut self) {
        for kind in SoundCueKind::ALL {
            self.invalidate_source(kind);
        }
        self.decoded.shrink_to_fit();
    }

    pub fn source_generation(&self, kind: SoundCueKind) -> u64 {
        self.source_generations.get(&kind).copied().unwrap_or(0)
    }

    pub fn clear_decoded_cache(&mut self) {
        self.decoded.clear();
        self.decoded.shrink_to_fit();
    }

    #[cfg(test)]
    pub(crate) fn decoded_cache_len(&self) -> usize {
        self.decoded.len()
    }

    #[cfg(test)]
    pub(crate) fn builtin_bytes_len(&self) -> usize {
        self.builtin_bytes.len()
    }
}

fn map_decode_error(err: CueDecodeError) -> SessionError {
    match err {
        CueDecodeError::TooLarge { max, .. } => SessionError::SoundCueTooLarge { max_bytes: max },
        CueDecodeError::TooLong { max_secs } => SessionError::SoundCueTooLong { max_secs },
        CueDecodeError::UnsupportedFormat(detail) => {
            SessionError::SoundCueUnsupportedFormat(detail)
        }
    }
}

fn safe_extension(path: &Path) -> String {
    path.extension()
        .and_then(|ext| ext.to_str())
        .map(|ext| ext.trim().to_ascii_lowercase())
        .filter(|ext| {
            !ext.is_empty() && ext.len() <= 8 && ext.bytes().all(|b| b.is_ascii_alphanumeric())
        })
        .unwrap_or_else(|| "cue".to_string())
}

fn decode_persisted_cue_file(
    dir: &Path,
    kind: SoundCueKind,
    filename: &str,
    source_label: &'static str,
) -> Option<Arc<[f32]>> {
    if !is_safe_cue_filename(filename) {
        return None;
    }
    let path = dir.join(filename);
    match std::fs::metadata(&path) {
        Ok(meta) if meta.is_file() && meta.len() <= MAX_CUE_FILE_BYTES as u64 => {
            match std::fs::read(&path) {
                Ok(bytes) => {
                    let ext = path.extension().and_then(|e| e.to_str());
                    match decode_cue_bytes(&bytes, ext) {
                        Ok(pcm) => return Some(Arc::from(pcm)),
                        Err(err) => {
                            tracing::warn!(
                                target: "session",
                                cue_id = kind.id(),
                                source = source_label,
                                max_secs = MAX_CUE_DURATION_SECS,
                                error = %err,
                                "failed to decode persisted sound cue, falling back"
                            );
                        }
                    }
                }
                Err(err) => {
                    tracing::warn!(
                        target: "session",
                        cue_id = kind.id(),
                        source = source_label,
                        error = %err,
                        "failed to read persisted sound cue, falling back"
                    );
                }
            }
        }
        Ok(_) => {
            tracing::warn!(
                target: "session",
                cue_id = kind.id(),
                source = source_label,
                max_bytes = MAX_CUE_FILE_BYTES,
                "persisted sound cue file exceeds size limit, falling back"
            );
        }
        Err(_) => {
            tracing::warn!(
                target: "session",
                cue_id = kind.id(),
                source = source_label,
                "persisted sound cue file is missing, falling back"
            );
        }
    }
    None
}

/// Decodes a single cue on demand with priority:
/// `custom_files` -> `pack_files` (`active_pack/`) -> `builtin_bytes` -> silent (`None`).
pub(crate) fn decode_cue_for_play_blocking(
    store_path: &Path,
    kind: SoundCueKind,
    custom_filename: Option<&str>,
    pack_filename: Option<&str>,
    builtin_bytes: Option<&[u8]>,
) -> Option<Arc<[f32]>> {
    if !store_path.as_os_str().is_empty() {
        if let Some(filename) = custom_filename
            && let Some(pcm) =
                decode_persisted_cue_file(&sound_cues_dir(store_path), kind, filename, "custom")
        {
            return Some(pcm);
        }
        if let Some(filename) = pack_filename
            && let Some(pcm) = decode_persisted_cue_file(
                &crate::sound_pack::active_pack_dir(store_path),
                kind,
                filename,
                "pack",
            )
        {
            return Some(pcm);
        }
    }

    let bytes = builtin_bytes?;
    match decode_cue_bytes(bytes, Some("ogg")) {
        Ok(pcm) => Some(Arc::from(pcm)),
        Err(err) => {
            tracing::warn!(
                target: "session",
                cue_id = kind.id(),
                error = %err,
                "failed to decode built-in sound cue"
            );
            None
        }
    }
}

/// Validates, decodes, and atomically copies a custom sound cue file into the app store.
pub fn import_custom_cue_blocking(
    store_path: &Path,
    kind: SoundCueKind,
    source_path: &Path,
) -> Result<(String, Arc<[f32]>), SessionError> {
    let meta = std::fs::metadata(source_path)
        .map_err(|err| SessionError::SoundCueUnsupportedFormat(err.to_string()))?;
    if !meta.is_file() {
        return Err(SessionError::SoundCueUnsupportedFormat(
            "selected path is not a regular file".into(),
        ));
    }
    if meta.len() > MAX_CUE_FILE_BYTES as u64 {
        return Err(SessionError::SoundCueTooLarge {
            max_bytes: MAX_CUE_FILE_BYTES,
        });
    }
    let bytes = std::fs::read(source_path)
        .map_err(|err| SessionError::SoundCueUnsupportedFormat(err.to_string()))?;
    if bytes.len() > MAX_CUE_FILE_BYTES {
        return Err(SessionError::SoundCueTooLarge {
            max_bytes: MAX_CUE_FILE_BYTES,
        });
    }

    let ext = safe_extension(source_path);
    let pcm = decode_cue_bytes(&bytes, Some(&ext)).map_err(map_decode_error)?;
    let filename = format!("{}.{ext}", kind.id());
    if !is_safe_cue_filename(&filename) {
        return Err(SessionError::SoundCueUnsupportedFormat(
            "invalid destination cue filename".into(),
        ));
    }

    let dir = sound_cues_dir(store_path);
    std::fs::create_dir_all(&dir)
        .map_err(|err| SessionError::Storage(format!("failed to create sound_cues dir: {err}")))?;
    let dest = dir.join(&filename);
    write_atomic_0600(&dest, &bytes)
        .map_err(|err| SessionError::Storage(format!("failed to save custom sound cue: {err}")))?;

    // Clean up any stale file for the same cue id with a previous extension.
    let prefix = format!("{}.", kind.id());
    if let Ok(entries) = std::fs::read_dir(&dir) {
        for entry in entries.flatten() {
            let name = entry.file_name();
            let name_str = name.to_string_lossy();
            if name_str.starts_with(&prefix) && name_str != filename {
                let _ = std::fs::remove_file(entry.path());
            }
        }
    }

    Ok((filename, Arc::from(pcm)))
}

/// Removes a previously imported custom sound cue file after validating its filename.
pub fn remove_custom_cue_file(store_path: &Path, filename: &str) -> Result<(), SessionError> {
    if !is_safe_cue_filename(filename) {
        return Err(SessionError::SoundCueUnsupportedFormat(
            "invalid custom cue filename".into(),
        ));
    }
    let path = sound_cues_dir(store_path).join(filename);
    match std::fs::remove_file(&path) {
        Ok(()) => Ok(()),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(err) => Err(SessionError::Storage(format!(
            "failed to remove custom sound cue: {err}"
        ))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn safe_cue_filename_rejects_traversal_and_separators() {
        assert!(is_safe_cue_filename("poke.ogg"));
        assert!(is_safe_cue_filename("channel_join.wav"));
        assert!(!is_safe_cue_filename(""));
        assert!(!is_safe_cue_filename("../poke.ogg"));
        assert!(!is_safe_cue_filename("sub/poke.ogg"));
        assert!(!is_safe_cue_filename("sub\\poke.ogg"));
        assert!(!is_safe_cue_filename("poke..ogg"));
        assert!(!is_safe_cue_filename("poke.ogg\0"));
    }

    #[test]
    fn import_replace_and_remove_custom_cue_atomically() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-sound-cue-store-{:x}",
            rand::random::<u64>()
        ));
        std::fs::create_dir_all(&dir).expect("create temp dir");
        let store_path = dir.join("preferences.json");

        let build_wav = |samples: &[i16]| -> Vec<u8> {
            let data_bytes = (samples.len() * 2) as u32;
            let mut out = Vec::with_capacity(44 + data_bytes as usize);
            out.extend_from_slice(b"RIFF");
            out.extend_from_slice(&(36 + data_bytes).to_le_bytes());
            out.extend_from_slice(b"WAVEfmt ");
            out.extend_from_slice(&16u32.to_le_bytes());
            out.extend_from_slice(&1u16.to_le_bytes());
            out.extend_from_slice(&1u16.to_le_bytes());
            out.extend_from_slice(&48_000u32.to_le_bytes());
            out.extend_from_slice(&(48_000u32 * 2).to_le_bytes());
            out.extend_from_slice(&2u16.to_le_bytes());
            out.extend_from_slice(&16u16.to_le_bytes());
            out.extend_from_slice(b"data");
            out.extend_from_slice(&data_bytes.to_le_bytes());
            for &s in samples {
                out.extend_from_slice(&s.to_le_bytes());
            }
            out
        };

        let src_wav = dir.join("custom.wav");
        std::fs::write(&src_wav, build_wav(&[1000i16; 960])).expect("write wav");
        let (filename, pcm) = import_custom_cue_blocking(&store_path, SoundCueKind::Poke, &src_wav)
            .expect("import wav");
        assert_eq!(filename, "poke.wav");
        assert_eq!(pcm.len(), 960 * 2);
        assert!(sound_cues_dir(&store_path).join("poke.wav").exists());

        // Replacing with an .ogg file removes the stale .wav entry.
        let src_ogg = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join("..")
            .join("assets")
            .join("sounds")
            .join("poke.ogg");
        let (next_filename, _) =
            import_custom_cue_blocking(&store_path, SoundCueKind::Poke, &src_ogg)
                .expect("replace with ogg");
        assert_eq!(next_filename, "poke.ogg");
        assert!(!sound_cues_dir(&store_path).join("poke.wav").exists());
        assert!(sound_cues_dir(&store_path).join("poke.ogg").exists());

        // Oversized file fails before copy.
        let huge = dir.join("huge.wav");
        std::fs::write(&huge, vec![0u8; MAX_CUE_FILE_BYTES + 1]).expect("write huge");
        assert!(matches!(
            import_custom_cue_blocking(&store_path, SoundCueKind::Poke, &huge),
            Err(SessionError::SoundCueTooLarge { .. })
        ));

        // Remove cleans up persisted file and rejects unsafe names.
        assert!(remove_custom_cue_file(&store_path, "../escape.ogg").is_err());
        remove_custom_cue_file(&store_path, "poke.ogg").expect("remove custom");
        assert!(!sound_cues_dir(&store_path).join("poke.ogg").exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn lazy_cue_store_keeps_compressed_bytes_evicts_pcm_and_falls_back_on_missing_custom() {
        let dir = std::env::temp_dir().join(format!(
            "flspeak-sound-cue-lazy-{:x}",
            rand::random::<u64>()
        ));
        std::fs::create_dir_all(&dir).expect("create temp dir");
        let store_path = dir.join("preferences.json");
        let builtin_ogg = std::fs::read(
            PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .join("..")
                .join("..")
                .join("assets")
                .join("sounds")
                .join("poke.ogg"),
        )
        .expect("read built-in poke.ogg");

        let mut store = SoundCueStore::new();
        let initial_gen = store.source_generation(SoundCueKind::Poke);
        store.set_builtin_bytes(SoundCueKind::Poke, Arc::from(builtin_ogg.clone()));
        assert_eq!(store.builtin_bytes_len(), 1);
        assert_eq!(store.decoded_cache_len(), 0);
        assert_ne!(store.source_generation(SoundCueKind::Poke), initial_gen);

        // Missing persisted custom cue falls back to built-in compressed bytes.
        let decoded = decode_cue_for_play_blocking(
            &store_path,
            SoundCueKind::Poke,
            Some("missing.ogg"),
            None,
            store.builtin_bytes(SoundCueKind::Poke).as_deref(),
        )
        .expect("decode fallback built-in");
        assert!(!decoded.is_empty());

        // Priority: custom_files > pack_files > builtin > silent.
        let build_wav = |frames: usize, sample: i16| -> Vec<u8> {
            let data_bytes = (frames * 2) as u32;
            let mut out = Vec::with_capacity(44 + data_bytes as usize);
            out.extend_from_slice(b"RIFF");
            out.extend_from_slice(&(36 + data_bytes).to_le_bytes());
            out.extend_from_slice(b"WAVEfmt ");
            out.extend_from_slice(&16u32.to_le_bytes());
            out.extend_from_slice(&1u16.to_le_bytes());
            out.extend_from_slice(&1u16.to_le_bytes());
            out.extend_from_slice(&48_000u32.to_le_bytes());
            out.extend_from_slice(&(48_000u32 * 2).to_le_bytes());
            out.extend_from_slice(&2u16.to_le_bytes());
            out.extend_from_slice(&16u16.to_le_bytes());
            out.extend_from_slice(b"data");
            out.extend_from_slice(&data_bytes.to_le_bytes());
            for _ in 0..frames {
                out.extend_from_slice(&sample.to_le_bytes());
            }
            out
        };
        let pack_dir = crate::sound_pack::active_pack_dir(&store_path);
        std::fs::create_dir_all(&pack_dir).expect("create active_pack dir");
        std::fs::write(pack_dir.join("poke.wav"), build_wav(480, 1200)).expect("write pack wav");
        let pack_decoded = decode_cue_for_play_blocking(
            &store_path,
            SoundCueKind::Poke,
            None,
            Some("poke.wav"),
            store.builtin_bytes(SoundCueKind::Poke).as_deref(),
        )
        .expect("decode pack wav");
        assert_eq!(pack_decoded.len(), 480 * 2);

        std::fs::write(
            sound_cues_dir(&store_path).join("poke.wav"),
            build_wav(960, 1200),
        )
        .expect("write custom wav");
        let custom_decoded = decode_cue_for_play_blocking(
            &store_path,
            SoundCueKind::Poke,
            Some("poke.wav"),
            Some("poke.wav"),
            store.builtin_bytes(SoundCueKind::Poke).as_deref(),
        )
        .expect("decode custom wav over pack");
        assert_eq!(custom_decoded.len(), 960 * 2);

        // Non-builtin cue with neither custom nor pack stays silent (None).
        assert!(
            decode_cue_for_play_blocking(
                &store_path,
                SoundCueKind::ChannelSwitched,
                None,
                None,
                None,
            )
            .is_none()
        );

        store.put_cached(SoundCueKind::Poke, Arc::clone(&decoded));
        assert_eq!(store.decoded_cache_len(), 1);
        store.clear_decoded_cache();
        assert_eq!(store.decoded_cache_len(), 0);
        assert_eq!(store.builtin_bytes_len(), 1);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
