pub(crate) const BUNDLE_ID: Option<&str> = option_env!("HEX_FORK_MAC_BUNDLE_ID");

pub(crate) fn default_bundle_id(test_build: bool, fork_id: Option<&str>) -> &str {
    if test_build {
        "anomaly.hex.test"
    } else {
        fork_id.unwrap_or("anomaly.hex")
    }
}

pub(crate) fn matches(bundle_id: &str, fork_id: Option<&str>) -> bool {
    fork_id
        .is_some_and(|id| bundle_id == id || bundle_id.strip_suffix(".scrawl-helper") == Some(id))
}

pub(crate) fn driver_fallback() -> &'static str {
    if BUNDLE_ID.is_some() {
        "/Applications/Hex Fork.app/Contents/Library/HexMicrophone.driver"
    } else {
        "/Applications/Hex.app/Contents/Library/HexMicrophone.driver"
    }
}
