//! Utility helpers for atomic filesystem mutations, subprocess execution, validation, and sandboxing.

pub mod atomic_write;
pub mod process;
pub mod sandbox;
pub mod validator;

pub use validator::{
    get_default_allowed_roots, strip_unc_prefix, validate_eartrumpet_theme, validate_mod_id,
    validate_performance_profile, validate_safe_name, validate_safe_path, validate_service_name,
    ConfigFormat, ALLOWED_SERVICES,
};
