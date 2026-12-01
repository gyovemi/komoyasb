//! Virtual sandbox isolation and path remapping for dry-run evaluations.
//!
//! Intercepts filesystem reads and writes when `UI_SANDBOX_DIR` is set or during
//! dry-run provisioning simulations, projecting configuration targets into an isolated
//! shadow directory structure to maintain host system safety.

use crate::error::AppError;
use crate::utils::validator::strip_unc_prefix;
use std::fs;
use std::path::{Component, Path, PathBuf};
use uuid::Uuid;

/// RAII guard for a temporary shadow sandbox directory that removes the directory on drop
/// unless [`TempShadowGuard::keep`] is called.
#[derive(Debug)]
pub struct TempShadowGuard {
    path: PathBuf,
    keep: bool,
}

impl TempShadowGuard {
    /// Returns the filesystem path of the managed temporary shadow directory.
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Prevents the directory from being deleted when the guard is dropped, returning its path.
    pub fn keep(mut self) -> PathBuf {
        self.keep = true;
        self.path.clone()
    }
}

impl Drop for TempShadowGuard {
    fn drop(&mut self) {
        if !self.keep {
            let _ = fs::remove_dir_all(&self.path);
        }
    }
}

/// Strips `prefix` from `path` using case-insensitive component matching on Windows,
/// ensuring strict directory boundary matching (so `C:\sandbox_evil` never matches `C:\sandbox`).
fn strip_prefix_case_insensitive(path: &Path, prefix: &Path) -> Option<PathBuf> {
    let mut path_comps = path.components();
    for pre_comp in prefix.components() {
        let p_comp = path_comps.next()?;
        if p_comp.as_os_str().to_string_lossy().to_lowercase()
            != pre_comp.as_os_str().to_string_lossy().to_lowercase()
        {
            return None;
        }
    }
    Some(path_comps.collect())
}

/// Runtime context tracking whether sandbox isolation is active and remapping targets.
#[derive(Debug, Clone)]
pub struct SandboxContext {
    /// Whether virtual sandboxing is currently active.
    pub is_sandboxed: bool,
    /// Root path of the sandbox shadow filesystem if configured.
    pub sandbox_path: Option<PathBuf>,
    /// Base repository directory of the live non-sandboxed environment.
    pub live_working_dir: PathBuf,
}

impl SandboxContext {
    /// Creates a new `SandboxContext` inspecting `UI_SANDBOX_DIR` environment override.
    ///
    /// # Arguments
    ///
    /// * `live_working_dir` - Live repository directory to associate with this context.
    ///
    /// # Returns
    ///
    /// Configured [`SandboxContext`] with isolation enabled if `UI_SANDBOX_DIR` is present.
    pub fn new(live_working_dir: PathBuf) -> Self {
        let sandbox_env = std::env::var("UI_SANDBOX_DIR")
            .ok()
            .filter(|s| !s.trim().is_empty());
        match sandbox_env {
            Some(dir_str) => {
                let sandbox_root = PathBuf::from(dir_str);
                Self {
                    is_sandboxed: true,
                    sandbox_path: Some(sandbox_root),
                    live_working_dir,
                }
            }
            None => Self {
                is_sandboxed: false,
                sandbox_path: None,
                live_working_dir,
            },
        }
    }

    /// Creates an isolated temporary shadow sandbox root for dry-run simulation.
    ///
    /// # Returns
    ///
    /// * `Ok(PathBuf)` - Path to newly created temporary sandbox root.
    /// * `Err(AppError)` - If directory creation fails.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::IoError`] if the temporary directory hierarchy cannot be created.
    pub fn create_temp_shadow_root() -> Result<PathBuf, AppError> {
        let system_temp_dir = std::env::temp_dir();
        let shadow_path = system_temp_dir.join(format!("komoyasb-dryrun-{}", Uuid::new_v4()));

        fs::create_dir(&shadow_path).map_err(|e| {
            AppError::io(format!(
                "Failed to create shadow root at {}: {}",
                shadow_path.display(),
                e
            ))
        })?;

        Ok(shadow_path)
    }

    /// Creates an isolated temporary shadow sandbox root wrapped in a [`TempShadowGuard`]
    /// that automatically cleans up the directory on drop unless kept.
    pub fn create_temp_shadow_guard() -> Result<TempShadowGuard, AppError> {
        let path = Self::create_temp_shadow_root()?;
        Ok(TempShadowGuard { path, keep: false })
    }

    /// Locates the generated `ledger.json` within a given shadow root or explicit ledger path.
    ///
    /// # Arguments
    ///
    /// * `explicit_path` - Optional exact path where ledger was instructed to write.
    /// * `shadow_root` - Optional shadow root directory to check for `ledger.json`.
    ///
    /// # Returns
    ///
    /// * `Ok(PathBuf)` - Validated path to existing ledger JSON file.
    /// * `Err(AppError)` - If ledger cannot be found in candidate locations.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::IoError`] if the ledger does not exist.
    pub fn find_ledger(
        explicit_path: Option<&Path>,
        shadow_root: Option<&Path>,
    ) -> Result<PathBuf, AppError> {
        if let Some(explicit_ledger) = explicit_path {
            if explicit_ledger.exists() {
                return Ok(explicit_ledger.to_path_buf());
            }
        }

        if let Some(shadow_dir) = shadow_root {
            let candidate_path = shadow_dir.join("ledger.json");
            if candidate_path.exists() {
                return Ok(candidate_path);
            }
        }

        Err(AppError::io(
            "Execution ledger.json not found in target shadow path",
        ))
    }

    /// Remaps a target path if sandbox virtualization is active.
    ///
    /// Translates live user configuration paths (e.g. `~/.config/komorebi/komorebi.json`
    /// or repository paths) into isolated virtual locations inside `sandbox_path`.
    ///
    /// # Arguments
    ///
    /// * `path` - Target filesystem path candidate.
    ///
    /// # Returns
    ///
    /// Virtualized [`PathBuf`] pointing into the sandbox root if sandboxing is active,
    /// or the unchanged original path if running against the live system.
    pub fn remap_path<P: AsRef<Path>>(&self, path: P) -> PathBuf {
        let original_path = path.as_ref();
        if !self.is_sandboxed {
            return original_path.to_path_buf();
        }

        let sandbox_root = match &self.sandbox_path {
            Some(root) => strip_unc_prefix(root),
            None => return original_path.to_path_buf(),
        };

        let clean_original = strip_unc_prefix(original_path);

        // Reject/sanitize any parent-directory traversal BEFORE checking starts_with(sandbox_root)
        // so paths like `C:\sandbox\..\Windows\System32` cannot pass through untouched.
        let has_parent_dir = clean_original
            .components()
            .any(|c| matches!(c, Component::ParentDir));
        if has_parent_dir {
            let safe_components: PathBuf = clean_original
                .components()
                .filter_map(|component| match component {
                    Component::Normal(normal_segment) => Some(normal_segment),
                    _ => None,
                })
                .collect();
            return sandbox_root.join(safe_components);
        }

        // If path is already inside sandbox (case-insensitive, directory-boundary aware), return as is
        if strip_prefix_case_insensitive(&clean_original, &sandbox_root).is_some() {
            return clean_original;
        }

        // Check if inside repo live_working_dir
        let clean_live_dir = strip_unc_prefix(&self.live_working_dir);
        if let Some(relative_repo_path) =
            strip_prefix_case_insensitive(&clean_original, &clean_live_dir)
        {
            return sandbox_root.join("repo").join(relative_repo_path);
        }

        // Check if inside user profile
        if let Ok(user_home) = std::env::var("USERPROFILE") {
            let clean_home = strip_unc_prefix(Path::new(&user_home));
            if let Some(relative_home_path) =
                strip_prefix_case_insensitive(&clean_original, &clean_home)
            {
                return sandbox_root.join("userprofile").join(relative_home_path);
            }
        }

        // Fallback: strip root / prefix and append normal path components to sandbox root
        let path_components: PathBuf = clean_original
            .components()
            .filter_map(|component| match component {
                Component::Normal(normal_segment) => Some(normal_segment),
                _ => None,
            })
            .collect();
        sandbox_root.join(path_components)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn test_sandbox_context_creation() {
        let live_path = PathBuf::from("C:\\test\\live");
        let context = SandboxContext::new(live_path.clone());
        assert_eq!(context.live_working_dir, live_path);
    }

    #[test]
    fn test_sandbox_context_with_env_override() {
        let live_path = PathBuf::from("C:\\test\\live");
        let fake_sandbox = "C:\\fake\\sandbox_root";
        std::env::set_var("UI_SANDBOX_DIR", fake_sandbox);

        let context = SandboxContext::new(live_path.clone());
        assert!(context.is_sandboxed);
        assert_eq!(context.sandbox_path, Some(PathBuf::from(fake_sandbox)));

        std::env::remove_var("UI_SANDBOX_DIR");
        let context_disabled = SandboxContext::new(live_path);
        assert!(!context_disabled.is_sandboxed);
        assert_eq!(context_disabled.sandbox_path, None);
    }

    #[test]
    fn test_remap_path_when_not_sandboxed() {
        let live_path = PathBuf::from("C:\\test\\live");
        let context = SandboxContext {
            is_sandboxed: false,
            sandbox_path: None,
            live_working_dir: live_path,
        };

        let target = PathBuf::from("C:\\some\\arbitrary\\file.txt");
        assert_eq!(context.remap_path(&target), target);
    }

    #[test]
    fn test_remap_path_already_inside_sandbox_passthrough() {
        let sandbox_root = PathBuf::from("C:\\sandbox");
        let context = SandboxContext {
            is_sandboxed: true,
            sandbox_path: Some(sandbox_root.clone()),
            live_working_dir: PathBuf::from("C:\\repo"),
        };

        let inside_sandbox = sandbox_root.join("repo").join("configs").join("test.json");
        assert_eq!(context.remap_path(&inside_sandbox), inside_sandbox);
    }

    #[test]
    fn test_remap_path_inside_repo() {
        let repo_root = PathBuf::from("C:\\my_repo");
        let sandbox_root = PathBuf::from("C:\\sandbox_dir");
        let context = SandboxContext {
            is_sandboxed: true,
            sandbox_path: Some(sandbox_root.clone()),
            live_working_dir: repo_root.clone(),
        };

        let repo_file = repo_root.join("themes").join("tokyo.json");
        let remapped = context.remap_path(&repo_file);
        assert_eq!(
            remapped,
            sandbox_root.join("repo").join("themes").join("tokyo.json")
        );
    }

    #[test]
    fn test_remap_path_inside_userprofile() {
        let dummy_home = "C:\\Users\\TestUser";
        std::env::set_var("USERPROFILE", dummy_home);

        let sandbox_root = PathBuf::from("C:\\sandbox_dir");
        let context = SandboxContext {
            is_sandboxed: true,
            sandbox_path: Some(sandbox_root.clone()),
            live_working_dir: PathBuf::from("C:\\repo"),
        };

        let config_file = PathBuf::from(dummy_home)
            .join(".config")
            .join("komorebi")
            .join("komorebi.json");
        let remapped = context.remap_path(&config_file);
        assert_eq!(
            remapped,
            sandbox_root
                .join("userprofile")
                .join(".config")
                .join("komorebi")
                .join("komorebi.json")
        );
    }

    #[test]
    fn test_remap_path_path_traversal_sanitization() {
        let sandbox_root = PathBuf::from("C:\\sandbox_dir");
        let context = SandboxContext {
            is_sandboxed: true,
            sandbox_path: Some(sandbox_root.clone()),
            live_working_dir: PathBuf::from("C:\\repo"),
        };

        // Attempting path traversal with ".." segments
        let traversal_path = PathBuf::from("C:\\Windows\\..\\secret\\passwords.txt");
        let remapped = context.remap_path(&traversal_path);

        // All ".." components are stripped by .filter_map(Component::Normal)
        assert!(!remapped.to_string_lossy().contains(".."));
        assert!(remapped.starts_with(&sandbox_root));
    }

    #[test]
    fn test_create_temp_shadow_root() {
        let temp_root = SandboxContext::create_temp_shadow_root().unwrap();
        assert!(temp_root.exists());
        assert!(temp_root.is_dir());
        let file_name = temp_root.file_name().unwrap().to_string_lossy();
        assert!(file_name.starts_with("komoyasb-dryrun-"));

        // Clean up created directory
        let _ = fs::remove_dir_all(&temp_root);
    }

    #[test]
    fn test_remap_path_parent_dir_inside_sandbox_sanitized() {
        let sandbox_root = PathBuf::from(r"C:\sandbox");
        let context = SandboxContext {
            is_sandboxed: true,
            sandbox_path: Some(sandbox_root.clone()),
            live_working_dir: PathBuf::from(r"C:\repo"),
        };

        let escape_attempt = PathBuf::from(r"C:\sandbox\..\Windows\System32\cmd.exe");
        let remapped = context.remap_path(&escape_attempt);
        assert!(!remapped.to_string_lossy().contains(".."));
        assert!(remapped.starts_with(&sandbox_root));
    }

    #[test]
    fn test_remap_path_sibling_prefix_not_passed_through() {
        let sandbox_root = PathBuf::from(r"C:\sandbox");
        let context = SandboxContext {
            is_sandboxed: true,
            sandbox_path: Some(sandbox_root.clone()),
            live_working_dir: PathBuf::from(r"C:\repo"),
        };

        let sibling = PathBuf::from(r"C:\sandbox_evil\secret.txt");
        let remapped = context.remap_path(&sibling);
        assert_ne!(remapped, sibling);
        assert!(remapped.starts_with(&sandbox_root));
    }

    #[test]
    fn test_remap_path_verbatim_unc_prefix_stripped() {
        let repo_root = PathBuf::from(r"\\?\C:\my_repo");
        let sandbox_root = PathBuf::from(r"\\?\C:\sandbox_dir");
        let context = SandboxContext {
            is_sandboxed: true,
            sandbox_path: Some(sandbox_root),
            live_working_dir: repo_root,
        };

        let repo_file = PathBuf::from(r"\\?\C:\my_repo\themes\tokyo.json");
        let remapped = context.remap_path(&repo_file);
        assert_eq!(
            remapped,
            PathBuf::from(r"C:\sandbox_dir")
                .join("repo")
                .join("themes")
                .join("tokyo.json")
        );
    }

    #[test]
    fn test_temp_shadow_guard_drops_directory_and_keep_preserves() {
        let dropped_path = {
            let guard = SandboxContext::create_temp_shadow_guard().unwrap();
            let p = guard.path().to_path_buf();
            assert!(p.exists());
            assert!(p.is_dir());
            p
        };
        assert!(!dropped_path.exists());

        let kept_path = {
            let guard = SandboxContext::create_temp_shadow_guard().unwrap();
            guard.keep()
        };
        assert!(kept_path.exists());
        let _ = fs::remove_dir_all(&kept_path);
    }

    #[test]
    fn test_find_ledger_explicit_path_found() {
        let test_dir = tempdir().unwrap();
        let explicit_ledger = test_dir.path().join("custom_ledger.json");
        fs::write(&explicit_ledger, "{\"session\": \"test\"}").unwrap();

        let result = SandboxContext::find_ledger(Some(&explicit_ledger), None);
        assert!(result.is_ok());
        assert_eq!(result.unwrap(), explicit_ledger);
    }

    #[test]
    fn test_find_ledger_shadow_root_fallback() {
        let test_dir = tempdir().unwrap();
        let shadow_ledger = test_dir.path().join("ledger.json");
        fs::write(&shadow_ledger, "{\"session\": \"shadow\"}").unwrap();

        let missing_explicit = test_dir.path().join("missing.json");
        let result = SandboxContext::find_ledger(Some(&missing_explicit), Some(test_dir.path()));
        assert!(result.is_ok());
        assert_eq!(result.unwrap(), shadow_ledger);
    }

    #[test]
    fn test_find_ledger_both_missing_returns_io_error() {
        let test_dir = tempdir().unwrap();
        let missing_explicit = test_dir.path().join("missing.json");
        let result = SandboxContext::find_ledger(Some(&missing_explicit), Some(test_dir.path()));
        assert!(result.is_err());
        match result.unwrap_err() {
            AppError::IoError { message, .. } => {
                assert!(message.contains("ledger.json not found"));
            }
            other => panic!("Expected IoError, got {:?}", other),
        }
    }
}
