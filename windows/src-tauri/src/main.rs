#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    if let Some(origin) = std::env::args().nth(1).filter(|s| s.starts_with("chrome-extension://")) {
        if !thoughtvault_lib::voys::allowed(&origin) { std::process::exit(1); }
        let _ = thoughtvault_lib::voys::bridge();
        return;
    }
    // MCP clients start `ThoughtVault.exe --mcp` as a stdio server: no window, no single-instance check.
    if std::env::args().skip(1).any(|arg| arg == "--mcp") {
        std::process::exit(thoughtvault_lib::run_mcp_bridge());
    }
    thoughtvault_lib::run()
}
