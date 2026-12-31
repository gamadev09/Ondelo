#![windows_subsystem = "windows"]

use serde::{Deserialize, Serialize};
use std::env;
use std::fs::{self, File};
use std::io::{self, Read, Seek, SeekFrom};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;
use tao::dpi::LogicalSize;
use tao::event::{Event, WindowEvent};
use tao::event_loop::{ControlFlow, EventLoopBuilder, EventLoopProxy};
use tao::platform::windows::WindowExtWindows;
use tao::window::WindowBuilder;
use windows_sys::Win32::Graphics::Dwm::{DwmSetWindowAttribute, DWMWA_USE_IMMERSIVE_DARK_MODE, DWMWA_WINDOW_CORNER_PREFERENCE};
use windows_sys::Win32::System::Console::{AttachConsole, ATTACH_PARENT_PROCESS};
use winreg::enums::*;
use winreg::RegKey;
use wry::WebViewBuilder;

const APP_NAME: &str = "Ondelo";
const APP_VERSION: &str = "1.0.0";
const APP_PUBLISHER: &str = "gamadev09";
const APP_EXE: &str = "Ondelo.exe";
const UNINSTALL_REG_KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Uninstall\Ondelo";
const PAYLOAD_MAGIC: &[u8; 8] = b"ONDPAY01";
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

const UI_HTML: &str = include_str!("ui.html");
const ICON_B64: &str = include_str!(concat!(env!("OUT_DIR"), "/icon_b64.txt"));

#[derive(Debug, Clone)]
enum UserEvent {
    EvalJs(String),
    Quit,
}

#[derive(Deserialize)]
#[serde(tag = "cmd", rename_all = "snake_case")]
enum IpcMsg {
    Ready,
    Drag,
    Minimize,
    Close,
    Browse,
    Install {
        #[serde(rename = "installDir")]
        install_dir: String,
        #[serde(rename = "startMenu")]
        start_menu: bool,
        desktop: bool,
    },
    Uninstall {
        #[serde(rename = "installDir")]
        install_dir: String,
    },
    LaunchAndClose {
        #[serde(rename = "installDir")]
        install_dir: String,
    },
}

#[derive(Serialize)]
struct InitConfig {
    mode: String,
    version: String,
    #[serde(rename = "installDir")]
    install_dir: String,
    #[serde(rename = "iconBase64")]
    icon_base64: String,
    #[serde(rename = "hasPayload")]
    has_payload: bool,
    #[serde(rename = "payloadSizeLabel")]
    payload_size_label: String,
}

struct PayloadInfo {
    stub_len: u64,
    payload_offset: u64,
    payload_len: u64,
}

struct CliArgs {
    uninstall: bool,
    silent: bool,
    help: bool,
    dir: Option<String>,
    start_menu: bool,
    desktop: bool,
    launch: bool,
}

fn parse_cli() -> CliArgs {
    let mut args = CliArgs {
        uninstall: false,
        silent: false,
        help: false,
        dir: None,
        start_menu: true,
        desktop: false,
        launch: false,
    };
    let mut iter = env::args().skip(1);
    while let Some(arg) = iter.next() {
        match arg.as_str() {
            "--uninstall" | "/U" | "/u" => args.uninstall = true,
            "--silent" | "-s" | "/S" | "/s" => args.silent = true,
            "--help" | "-h" | "/?" => args.help = true,
            "--desktop" => args.desktop = true,
            "--no-desktop" => args.desktop = false,
            "--no-startmenu" => args.start_menu = false,
            "--launch" => args.launch = true,
            "--dir" => {
                if let Some(d) = iter.next() {
                    args.dir = Some(d);
                }
            }
            s if s.starts_with("--dir=") => {
                args.dir = Some(s.trim_start_matches("--dir=").to_string());
            }
            _ => {}
        }
    }
    args
}

fn default_install_dir() -> PathBuf {
    if let Ok(local) = env::var("LOCALAPPDATA") {
        PathBuf::from(local).join("Programs").join(APP_NAME)
    } else {
        PathBuf::from(r"C:\Program Files").join(APP_NAME)
    }
}

fn detect_payload(exe_path: &Path) -> Option<PayloadInfo> {
    let mut f = File::open(exe_path).ok()?;
    let total_len = f.metadata().ok()?.len();
    if total_len < 16 {
        return None;
    }
    f.seek(SeekFrom::End(-16)).ok()?;
    let mut footer = [0u8; 16];
    f.read_exact(&mut footer).ok()?;
    if &footer[8..16] != PAYLOAD_MAGIC {
        return None;
    }
    let payload_len = u64::from_le_bytes(footer[0..8].try_into().ok()?);
    if payload_len == 0 || payload_len + 16 > total_len {
        return None;
    }
    let payload_offset = total_len - 16 - payload_len;
    Some(PayloadInfo {
        stub_len: payload_offset,
        payload_offset,
        payload_len,
    })
}

fn format_bytes(bytes: u64) -> String {
    const MB: f64 = 1024.0 * 1024.0;
    format!("{:.1} MB", bytes as f64 / MB)
}

fn attach_parent_console() {
    unsafe {
        AttachConsole(ATTACH_PARENT_PROCESS);
    }
}

fn run_cli_mode(cli: &CliArgs) -> i32 {
    attach_parent_console();
    if cli.help {
        println!("Ondelo Desktop Installer v{}", APP_VERSION);
        println!("Usage: Ondelo-Setup.exe [options]");
        println!("  --silent, /S         Install or uninstall silently without UI");
        println!("  --dir=<path>         Target installation directory");
        println!("  --desktop            Create a Desktop shortcut");
        println!("  --no-startmenu       Skip Start Menu shortcut");
        println!("  --launch             Launch Ondelo after silent install");
        println!("  --uninstall          Uninstall Ondelo");
        return 0;
    }

    let target_dir = cli
        .dir
        .as_ref()
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            if cli.uninstall {
                installed_dir_from_registry().unwrap_or_else(default_install_dir)
            } else {
                default_install_dir()
            }
        });

    if cli.uninstall {
        println!("[Ondelo] Uninstalling from {}...", target_dir.display());
        match perform_uninstall(&target_dir, |pct, status, _| {
            println!("[Ondelo] {:>3}% {}", pct, status);
        }) {
            Ok(()) => {
                println!("[Ondelo] Uninstall complete.");
                0
            }
            Err(e) => {
                eprintln!("[Ondelo] Uninstall failed: {}", e);
                1
            }
        }
    } else {
        println!("[Ondelo] Installing v{} to {}...", APP_VERSION, target_dir.display());
        match perform_install(&target_dir, cli.start_menu, cli.desktop, |pct, status, _| {
            println!("[Ondelo] {:>3}% {}", pct, status);
        }) {
            Ok(()) => {
                println!("[Ondelo] Installation complete.");
                if cli.launch {
                    launch_app(&target_dir);
                }
                0
            }
            Err(e) => {
                eprintln!("[Ondelo] Installation failed: {}", e);
                1
            }
        }
    }
}

fn installed_dir_from_registry() -> Option<PathBuf> {
    let hkcu = RegKey::predef(HKEY_CURRENT_USER);
    let key = hkcu.open_subkey(UNINSTALL_REG_KEY).ok()?;
    let loc: String = key.get_value("InstallLocation").ok()?;
    if loc.trim().is_empty() {
        None
    } else {
        Some(PathBuf::from(loc))
    }
}

fn kill_running_app() {
    let _ = Command::new("taskkill")
        .args(["/F", "/IM", APP_EXE])
        .creation_flags(CREATE_NO_WINDOW)
        .status();
}

fn create_shortcut(lnk_path: &Path, target_exe: &Path, working_dir: &Path) -> io::Result<()> {
    if let Some(parent) = lnk_path.parent() {
        fs::create_dir_all(parent)?;
    }
    let esc = |p: &Path| p.to_string_lossy().replace('\'', "''");
    let script = format!(
        "$ws = New-Object -ComObject WScript.Shell; \
         $s = $ws.CreateShortcut('{}'); \
         $s.TargetPath = '{}'; \
         $s.WorkingDirectory = '{}'; \
         $s.IconLocation = '{},0'; \
         $s.Description = 'Ondelo Desktop'; \
         $s.Save()",
        esc(lnk_path),
        esc(target_exe),
        esc(working_dir),
        esc(target_exe)
    );
    let status = Command::new("powershell")
        .args(["-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", &script])
        .creation_flags(CREATE_NO_WINDOW)
        .status()?;
    if !status.success() {
        return Err(io::Error::new(io::ErrorKind::Other, "Failed to create shortcut"));
    }
    Ok(())
}

fn start_menu_lnk() -> Option<PathBuf> {
    let appdata = env::var("APPDATA").ok()?;
    Some(
        PathBuf::from(appdata)
            .join(r"Microsoft\Windows\Start Menu\Programs")
            .join(format!("{}.lnk", APP_NAME)),
    )
}

fn desktop_lnk() -> Option<PathBuf> {
    let profile = env::var("USERPROFILE").ok()?;
    Some(PathBuf::from(profile).join("Desktop").join(format!("{}.lnk", APP_NAME)))
}

struct SubFile {
    file: File,
    start: u64,
    len: u64,
    pos: u64,
}

impl SubFile {
    fn new(mut file: File, start: u64, len: u64) -> io::Result<Self> {
        file.seek(SeekFrom::Start(start))?;
        Ok(Self { file, start, len, pos: 0 })
    }
}

impl Read for SubFile {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if self.pos >= self.len {
            return Ok(0);
        }
        let max = ((self.len - self.pos) as usize).min(buf.len());
        let n = self.file.read(&mut buf[..max])?;
        self.pos += n as u64;
        Ok(n)
    }
}

impl Seek for SubFile {
    fn seek(&mut self, style: SeekFrom) -> io::Result<u64> {
        let next = match style {
            SeekFrom::Start(n) => n as i64,
            SeekFrom::End(n) => self.len as i64 + n,
            SeekFrom::Current(n) => self.pos as i64 + n,
        };
        if next < 0 {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "negative seek"));
        }
        self.pos = next as u64;
        self.file.seek(SeekFrom::Start(self.start + self.pos))?;
        Ok(self.pos)
    }
}

fn perform_install<F: Fn(u32, &str, &str)>(
    install_dir: &Path,
    add_start_menu: bool,
    add_desktop: bool,
    on_progress: F,
) -> Result<(), String> {
    let exe_path = env::current_exe().map_err(|e| e.to_string())?;
    let payload = detect_payload(&exe_path)
        .ok_or_else(|| "No embedded Ondelo payload found in this installer binary.".to_string())?;

    on_progress(3, "Preparing installation…", "");
    kill_running_app();
    fs::create_dir_all(install_dir).map_err(|e| format!("Cannot create folder: {}", e))?;

    let f = File::open(&exe_path).map_err(|e| e.to_string())?;
    let reader = SubFile::new(f, payload.payload_offset, payload.payload_len).map_err(|e| e.to_string())?;
    let mut archive = zip::ZipArchive::new(reader).map_err(|e| format!("Invalid payload archive: {}", e))?;

    let total_files = archive.len().max(1);
    let mut total_bytes: u64 = 0;

    for i in 0..archive.len() {
        let mut entry = archive.by_index(i).map_err(|e| e.to_string())?;
        let Some(rel_path) = entry.enclosed_name().map(|p| p.to_path_buf()) else {
            continue;
        };
        let out_path = install_dir.join(&rel_path);
        if entry.is_dir() {
            fs::create_dir_all(&out_path).map_err(|e| e.to_string())?;
        } else {
            if let Some(parent) = out_path.parent() {
                fs::create_dir_all(parent).map_err(|e| e.to_string())?;
            }
            let mut out_file = File::create(&out_path)
                .map_err(|e| format!("Failed writing {}: {}", rel_path.display(), e))?;
            total_bytes += io::copy(&mut entry, &mut out_file).map_err(|e| e.to_string())?;
        }

        if i % 3 == 0 || i + 1 == total_files {
            let pct = 5 + ((i + 1) * 80 / total_files) as u32;
            let name = rel_path.file_name().and_then(|n| n.to_str()).unwrap_or("");
            on_progress(pct, "Extracting Ondelo files…", name);
        }
    }

    // Write lightweight Uninstall.exe (just the stub, without the large payload)
    on_progress(88, "Installing uninstaller…", "Uninstall.exe");
    let uninstaller_path = install_dir.join("Uninstall.exe");
    {
        let mut src = File::open(&exe_path).map_err(|e| e.to_string())?;
        let mut dst = File::create(&uninstaller_path).map_err(|e| e.to_string())?;
        let mut limited = Read::by_ref(&mut src).take(payload.stub_len);
        io::copy(&mut limited, &mut dst).map_err(|e| e.to_string())?;
    }

    let app_exe = install_dir.join(APP_EXE);
    if add_start_menu {
        on_progress(92, "Creating Start Menu shortcut…", APP_NAME);
        if let Some(lnk) = start_menu_lnk() {
            let _ = create_shortcut(&lnk, &app_exe, install_dir);
        }
    }
    if add_desktop {
        on_progress(95, "Creating Desktop shortcut…", APP_NAME);
        if let Some(lnk) = desktop_lnk() {
            let _ = create_shortcut(&lnk, &app_exe, install_dir);
        }
    }

    on_progress(98, "Registering Ondelo in Windows…", "");
    let hkcu = RegKey::predef(HKEY_CURRENT_USER);
    let (key, _) = hkcu
        .create_subkey(UNINSTALL_REG_KEY)
        .map_err(|e| format!("Registry error: {}", e))?;
    let _ = key.set_value("DisplayName", &APP_NAME);
    let _ = key.set_value("DisplayVersion", &APP_VERSION);
    let _ = key.set_value("Publisher", &APP_PUBLISHER);
    let _ = key.set_value("DisplayIcon", &app_exe.to_string_lossy().to_string());
    let _ = key.set_value("InstallLocation", &install_dir.to_string_lossy().to_string());
    let _ = key.set_value(
        "UninstallString",
        &format!("\"{}\" --uninstall", uninstaller_path.to_string_lossy()),
    );
    let _ = key.set_value(
        "QuietUninstallString",
        &format!("\"{}\" --uninstall --silent", uninstaller_path.to_string_lossy()),
    );
    let _ = key.set_value("NoModify", &1u32);
    let _ = key.set_value("NoRepair", &1u32);
    let _ = key.set_value("EstimatedSize", &((total_bytes / 1024) as u32));

    on_progress(100, "Done", "");
    Ok(())
}

fn perform_uninstall<F: Fn(u32, &str, &str)>(install_dir: &Path, on_progress: F) -> Result<(), String> {
    on_progress(15, "Closing Ondelo…", "");
    kill_running_app();

    on_progress(35, "Removing shortcuts…", "");
    if let Some(lnk) = start_menu_lnk() {
        let _ = fs::remove_file(lnk);
    }
    if let Some(lnk) = desktop_lnk() {
        let _ = fs::remove_file(lnk);
    }

    on_progress(60, "Cleaning Windows registry…", "");
    let hkcu = RegKey::predef(HKEY_CURRENT_USER);
    let _ = hkcu.delete_subkey_all(UNINSTALL_REG_KEY);

    on_progress(80, "Removing application files…", &install_dir.to_string_lossy());
    if install_dir.exists() {
        let cur_exe = env::current_exe().ok();
        if let Ok(entries) = fs::read_dir(install_dir) {
            for entry in entries.flatten() {
                let path = entry.path();
                if cur_exe.as_ref().map(|c| c == &path).unwrap_or(false) {
                    continue;
                }
                if path.is_dir() {
                    let _ = fs::remove_dir_all(&path);
                } else {
                    let _ = fs::remove_file(&path);
                }
            }
        }
        // Schedule self-cleanup of Uninstall.exe and the empty install folder after exit
        let dir_str = install_dir.to_string_lossy().to_string();
        let _ = Command::new("cmd")
            .args([
                "/C",
                &format!("ping 127.0.0.1 -n 3 > nul & rmdir /S /Q \"{}\"", dir_str),
            ])
            .creation_flags(CREATE_NO_WINDOW)
            .spawn();
    }

    on_progress(100, "Removed", "");
    Ok(())
}

fn launch_app(install_dir: &Path) {
    let exe = install_dir.join(APP_EXE);
    if exe.is_file() {
        let _ = Command::new(&exe).current_dir(install_dir).spawn();
    }
}

fn apply_win11_style(hwnd: isize) {
    unsafe {
        let dark: i32 = 1;
        let _ = DwmSetWindowAttribute(
            hwnd as _,
            DWMWA_USE_IMMERSIVE_DARK_MODE as u32,
            &dark as *const _ as *const _,
            std::mem::size_of::<i32>() as u32,
        );
        let round: i32 = 2; // DWMWCP_ROUND
        let _ = DwmSetWindowAttribute(
            hwnd as _,
            DWMWA_WINDOW_CORNER_PREFERENCE as u32,
            &round as *const _ as *const _,
            std::mem::size_of::<i32>() as u32,
        );
    }
}

fn eval_js(proxy: &EventLoopProxy<UserEvent>, js: String) {
    let _ = proxy.send_event(UserEvent::EvalJs(js));
}

fn main() {
    let cli = parse_cli();
    if cli.help || cli.silent {
        std::process::exit(run_cli_mode(&cli));
    }

    let exe_path = env::current_exe().unwrap_or_default();
    let payload = detect_payload(&exe_path);
    let initial_dir = cli
        .dir
        .clone()
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            if cli.uninstall {
                installed_dir_from_registry().unwrap_or_else(default_install_dir)
            } else {
                default_install_dir()
            }
        });

    let event_loop = EventLoopBuilder::<UserEvent>::with_user_event().build();
    let proxy = event_loop.create_proxy();

    let window = WindowBuilder::new()
        .with_title("Ondelo Installer")
        .with_inner_size(LogicalSize::new(560.0, 448.0))
        .with_resizable(false)
        .with_decorations(false)
        .build(&event_loop)
        .expect("Failed to create installer window");

    if let Some(monitor) = window.current_monitor() {
        let m_size = monitor.size();
        let w_size = window.outer_size();
        let x = (m_size.width.saturating_sub(w_size.width)) / 2;
        let y = (m_size.height.saturating_sub(w_size.height)) / 2;
        window.set_outer_position(tao::dpi::PhysicalPosition::new(x as i32, y as i32));
    }

    apply_win11_style(window.hwnd());

    let mode_str = if cli.uninstall { "uninstall" } else { "install" }.to_string();
    let has_payload = payload.is_some();
    let payload_size_label = payload
        .as_ref()
        .map(|p| format_bytes(p.payload_len))
        .unwrap_or_else(|| "0 MB".to_string());
    let init_dir_str = initial_dir.to_string_lossy().to_string();

    let proxy_ipc = proxy.clone();
    let webview = WebViewBuilder::new()
        .with_html(UI_HTML)
        .with_background_color((11, 11, 13, 255))
        .with_ipc_handler(move |req| {
            let Ok(msg) = serde_json::from_str::<IpcMsg>(req.body()) else {
                return;
            };
            match msg {
                IpcMsg::Ready => {
                    let cfg = InitConfig {
                        mode: mode_str.clone(),
                        version: APP_VERSION.to_string(),
                        install_dir: init_dir_str.clone(),
                        icon_base64: ICON_B64.to_string(),
                        has_payload,
                        payload_size_label: payload_size_label.clone(),
                    };
                    if let Ok(json) = serde_json::to_string(&cfg) {
                        eval_js(&proxy_ipc, format!("window.__init({});", json));
                    }
                }
                IpcMsg::Drag => {
                    let _ = proxy_ipc.send_event(UserEvent::EvalJs("__DRAG__".into()));
                }
                IpcMsg::Minimize => {
                    let _ = proxy_ipc.send_event(UserEvent::EvalJs("__MIN__".into()));
                }
                IpcMsg::Close => {
                    let _ = proxy_ipc.send_event(UserEvent::Quit);
                }
                IpcMsg::Browse => {
                    let p = proxy_ipc.clone();
                    thread::spawn(move || {
                        if let Some(folder) = rfd::FileDialog::new().set_title("Choose Ondelo Install Folder").pick_folder() {
                            let target = if folder.file_name().and_then(|n| n.to_str()).map(|s| s.eq_ignore_ascii_case(APP_NAME)).unwrap_or(false) {
                                folder
                            } else {
                                folder.join(APP_NAME)
                            };
                            if let Ok(s) = serde_json::to_string(&target.to_string_lossy().to_string()) {
                                eval_js(&p, format!("window.__setDir({});", s));
                            }
                        }
                    });
                }
                IpcMsg::Install { install_dir, start_menu, desktop } => {
                    let p = proxy_ipc.clone();
                    thread::spawn(move || {
                        let res = perform_install(Path::new(&install_dir), start_menu, desktop, |pct, status, detail| {
                            let st = serde_json::to_string(status).unwrap_or_else(|_| "\"\"".into());
                            let dt = serde_json::to_string(detail).unwrap_or_else(|_| "\"\"".into());
                            eval_js(&p, format!("window.__progress({}, {}, {});", pct, st, dt));
                        });
                        match res {
                            Ok(()) => eval_js(&p, "window.__done(true, '');".into()),
                            Err(e) => {
                                let msg = serde_json::to_string(&e).unwrap_or_else(|_| "\"Error\"".into());
                                eval_js(&p, format!("window.__done(false, {});", msg));
                            }
                        }
                    });
                }
                IpcMsg::Uninstall { install_dir } => {
                    let p = proxy_ipc.clone();
                    thread::spawn(move || {
                        let res = perform_uninstall(Path::new(&install_dir), |pct, status, detail| {
                            let st = serde_json::to_string(status).unwrap_or_else(|_| "\"\"".into());
                            let dt = serde_json::to_string(detail).unwrap_or_else(|_| "\"\"".into());
                            eval_js(&p, format!("window.__progress({}, {}, {});", pct, st, dt));
                        });
                        match res {
                            Ok(()) => eval_js(&p, "window.__done(true, '');".into()),
                            Err(e) => {
                                let msg = serde_json::to_string(&e).unwrap_or_else(|_| "\"Error\"".into());
                                eval_js(&p, format!("window.__done(false, {});", msg));
                            }
                        }
                    });
                }
                IpcMsg::LaunchAndClose { install_dir } => {
                    launch_app(Path::new(&install_dir));
                    let _ = proxy_ipc.send_event(UserEvent::Quit);
                }
            }
        })
        .build(&window)
        .expect("Failed to initialize WebView2");

    event_loop.run(move |event, _, control_flow| {
        *control_flow = ControlFlow::Wait;
        match event {
            Event::WindowEvent { event: WindowEvent::CloseRequested, .. } => {
                *control_flow = ControlFlow::Exit;
            }
            Event::UserEvent(UserEvent::Quit) => {
                *control_flow = ControlFlow::Exit;
            }
            Event::UserEvent(UserEvent::EvalJs(js)) => match js.as_str() {
                "__DRAG__" => {
                    let _ = window.drag_window();
                }
                "__MIN__" => {
                    window.set_minimized(true);
                }
                _ => {
                    let _ = webview.evaluate_script(&js);
                }
            },
            _ => {}
        }
    });
}
