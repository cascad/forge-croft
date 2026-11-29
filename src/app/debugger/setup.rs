use super::*;
use std::sync::mpsc::{self, TryRecvError};

pub(in crate::app) type PythonDebugSetup = mpsc::Receiver<anyhow::Result<PathBuf>>;
pub(in crate::app) type PendingPythonDebug =
    Box<dyn FnOnce(&mut App, &anyhow::Result<PathBuf>) + Send>;

impl App {
    pub(in crate::app) fn prepare_python_debug(
        &mut self,
        resume: impl FnOnce(&mut App, PathBuf) + Send + 'static,
    ) {
        self.pending_python_debug.push(Box::new(move |app, result| {
            if let Ok(py) = result {
                resume(app, py.clone());
            }
        }));
        if self.python_debug_setup.is_none() {
            let (tx, rx) = mpsc::channel();
            std::thread::spawn(move || {
                let _ = tx.send(crate::dap::install::ensure_debug_venv());
            });
            self.python_debug_setup = Some(rx);
        }
        let keep_editor_focus = self.focus == Pane::Editor;
        self.show_debug_setup(String::from("Preparing Python debugger (debugpy)…"), false);
        if keep_editor_focus {
            self.focus_pane(Pane::Editor);
        }
    }

    pub(in crate::app) fn drain_python_debug_setup(&mut self) -> bool {
        let Some(rx) = &self.python_debug_setup else {
            return false;
        };
        let result = match rx.try_recv() {
            Ok(result) => result,
            Err(TryRecvError::Empty) => return false,
            Err(TryRecvError::Disconnected) => Err(anyhow::anyhow!("setup worker stopped")),
        };
        self.python_debug_setup = None;
        let pending = std::mem::take(&mut self.pending_python_debug);
        if pending.is_empty() {
            return false;
        }
        if let Err(e) = &result {
            self.debug_setup_error(format!("Python debugger (debugpy) setup failed: {e:#}"));
        }
        for resume in pending {
            resume(self, &result);
        }
        true
    }

    /// Reveal setup feedback without clearing a retained console.
    fn show_debug_setup(&mut self, message: String, is_error: bool) {
        self.show_tree = true;
        self.set_sidebar_view(SidebarView::RunDebug);
        self.run_debug.feedback = Some(message.clone());
        self.run_debug.feedback_is_error = is_error;
        self.status = message;
    }

    pub(in crate::app) fn debug_setup_error(&mut self, message: String) {
        self.disarm_failure_breakpoint();
        self.show_debug_setup(message, true);
    }

    /// Inspect the tools available to Croft, without downloading anything.
    pub(in crate::app) fn check_debug_setup(&mut self) {
        use crate::dap::install;

        let python = match install::ready_debug_python() {
            Some(path) => format!("Python (debugpy): {}", path.display()),
            None => match crate::lsp::install::uv_program() {
                Some(uv) => format!(
                    "Python (debugpy): uv at {}. F5 on a Python file prepares debugpy.",
                    uv.display()
                ),
                None => String::from(
                    "Python (debugpy): F5 on a Python file sets up uv and debugpy on this host.",
                ),
            },
        };
        let rust = match lldb_dap_path() {
            Some(path) => format!("Rust (LLDB): {path}"),
            None => format!("Rust: {}", lldb_dap_missing_message()),
        };
        let go = match install::dlv_program() {
            Ok(path) if install::go_on_path() => format!("Go (Delve): {}", path.display()),
            Ok(path) => format!(
                "Go (Delve): {}. Install Go on this host to build packages and tests.",
                path.display()
            ),
            Err(e) => format!("Go (Delve): {e}"),
        };
        self.show_debug_setup([python, rust, go].join("\n"), false);
        self.status = String::from("Debugger setup shown in Run and Debug");
    }
}
