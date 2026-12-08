// Fork (macOS, FORK.md "Jev key"): the HUD's Jev wave colour, appended to
// `rune_hud.wgsl` by `Painter::pipeline` in `src/rune_hud/painter.rs`. `u.ears.w` is
// `fork::jev_key::hud_wave()`: 0 leaves the wave as it is (every other OS, and the
// goldens), above 0 draws it in the dark appearance's system red. The plate is dark
// in either appearance, so the red is the same in both. A failed capture keeps its
// own colour (`u.ears.y`), and a field drawn in another surface keeps its own.
const JEV_RED: vec3f = vec3f(1.0, 0.271, 0.227);

fn jev_wave(color: vec3f) -> vec3f {
    if (dots_only || u.ears.w <= 0.0) {
        return color;
    }
    return mix(JEV_RED, color, clamp(u.ears.y, 0.0, 1.0));
}
