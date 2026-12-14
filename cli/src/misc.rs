//! skill and doctor. Two deliberate differences from the Python CLI: the
//! skill ships inside the binary (no SKILL.md beside it to lose), and doctor
//! reports the Rust engine instead of a Python version.

use crate::store::{self, err, Error, Res};
use crate::{output, Args, VERSION};
use serde_json::{json, Map, Value};
use std::path::{Path, PathBuf};
use std::process::Command;

const SKILL: &str = include_str!("../../SKILL.md");

fn home() -> PathBuf {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default()
}

fn executable() -> PathBuf {
    std::env::current_exe()
        .map(|path| store::resolve_path(&path))
        .unwrap_or_default()
}

fn skill_targets(agent: &str, root: &Path) -> Vec<PathBuf> {
    let shared = root.join(".agents/skills/ytmd/SKILL.md");
    let claude = root.join(".claude/skills/ytmd/SKILL.md");
    match agent {
        "shared" | "pi" | "codex" => vec![shared],
        "claude" => vec![claude],
        "all" => vec![shared, claude],
        _ => vec![],
    }
}

fn install_skill_file(destination: &Path) -> std::io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    std::fs::create_dir_all(destination.parent().unwrap_or(Path::new(".")))?;
    let staged = destination.with_file_name(".SKILL.md.new");
    std::fs::write(&staged, SKILL)?;
    std::fs::set_permissions(&staged, std::fs::Permissions::from_mode(0o644))?;
    std::fs::rename(&staged, destination)
}

pub fn skill(args: &Args) -> Res<i32> {
    let agent = args.str("agent").unwrap_or_else(|| "all".into());
    let (status_only, force) = (args.flag("status"), args.flag("force"));
    let packaged = format!("{} (built in)", store::path_str(&executable()));
    let project = match args.str("project") {
        Some(project) => {
            let candidate = store::expand_user(&project);
            if !candidate.is_dir() {
                return err(
                    "invalid_project",
                    format!("Project directory does not exist: {}", candidate.display()),
                );
            }
            Some(store::resolve_path(&candidate))
        }
        None if force => {
            return err(
                "usage",
                "--force is only needed with --project; user skills update in place.",
            )
        }
        None => None,
    };
    let destinations = skill_targets(&agent, project.as_deref().unwrap_or(&home()));
    if let Some(project) = &project {
        for destination in &destinations {
            if !store::resolve_path(destination).starts_with(project) {
                return err(
                    "unsafe_project_path",
                    format!(
                        "Project skill path resolves outside the project: {}",
                        destination.display()
                    ),
                );
            }
        }
    }
    let mut files: Vec<(PathBuf, bool, bool)> = destinations
        .iter()
        .map(|destination| {
            let exists = destination.is_file();
            let matches =
                exists && std::fs::read(destination).is_ok_and(|bytes| bytes == SKILL.as_bytes());
            (destination.clone(), exists, matches)
        })
        .collect();
    let conflict = files
        .iter()
        .find(|(_, exists, matches)| *exists && !matches);
    if let (Some(_), Some((path, _, _)), false, false) = (&project, conflict, status_only, force) {
        return err("skill_exists", format!("Project skill differs from this ytmd copy: {}. Review it, then rerun with --force to replace it.", path.display()));
    }
    if !status_only {
        for (destination, exists, matches) in files.iter_mut() {
            if !*matches {
                install_skill_file(destination)
                    .map_err(|e| Error::new("operation_failed", e.to_string()))?;
                (*exists, *matches) = (true, true);
            }
        }
    }
    let report = status_only || agent == "none";
    let status = if report {
        "status"
    } else if destinations.is_empty() {
        "noop"
    } else {
        "installed"
    };
    let data = json!({
        "status": status, "version": VERSION, "agent": agent,
        "scope": if project.is_some() { "project" } else { "user" },
        "project": project.as_ref().map(|p| store::path_str(p)),
        "packaged": packaged,
        "files": files.iter().map(|(path, exists, matches)| json!({"path": store::path_str(path), "exists": exists, "matches": matches})).collect::<Vec<_>>(),
    });
    let lines: Vec<String> = if report {
        let mut lines = vec![
            format!("packaged skill: {}", packaged),
            format!("ytmd {}", VERSION),
        ];
        for (path, exists, matches) in &files {
            let state = if *matches {
                "ready"
            } else if !exists {
                "missing"
            } else {
                "stale"
            };
            lines.push(format!("{}: {}", state, path.display()));
        }
        lines
    } else {
        let mut lines: Vec<String> = files
            .iter()
            .map(|(path, _, _)| format!("Installed skill → {}", path.display()))
            .collect();
        lines.push(
            if project.is_some() {
                "Commit the project skill file to share it with collaborators."
            } else {
                "Restart your coding agent to discover the skill."
            }
            .into(),
        );
        lines
    };
    let shown = if lines.is_empty() {
        "No skill destinations for --agent none.".to_string()
    } else {
        lines.join("\n")
    };
    output(&data, args, &shown);
    Ok(0)
}

// ---- doctor ---------------------------------------------------------------

fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let y = if month <= 2 { year - 1 } else { year };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let doy = (153 * (month + if month > 2 { -3 } else { 9 }) + 2) / 5 + day - 1;
    era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468
}

fn valid_date(year: i64, month: i64, day: i64) -> bool {
    let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
    let days = [
        31,
        if leap { 29 } else { 28 },
        31,
        30,
        31,
        30,
        31,
        31,
        30,
        31,
        30,
        31,
    ];
    (1..=12).contains(&month) && day >= 1 && day <= days[month as usize - 1]
}

fn ytdlp_diagnostics(binary: &Path) -> (Option<String>, Option<i64>, Vec<Value>) {
    let mut command = Command::new(binary);
    command.args(["--ignore-config", "--version"]);
    let result = (|| -> Result<(String, i64), String> {
        let (status, out, _) =
            ytmd_core::ytdlp::run_bounded(&mut command, 5).map_err(|e| e.message)?;
        let version = out
            .trim()
            .lines()
            .next()
            .unwrap_or("")
            .chars()
            .take(200)
            .collect::<String>();
        if !status.success() || out.trim().is_empty() {
            return Err("version command failed or returned no version".into());
        }
        let date = regex::Regex::new(r"^(\d{4})\.(\d{2})\.(\d{2})(?:\D|$)").expect("date");
        let Some(found) = date.captures(&version) else {
            return Err(format!(
                "{}\0{}",
                version, "version has no recognizable release date"
            ));
        };
        let (y, m, d) = (
            found[1].parse().unwrap_or(0),
            found[2].parse().unwrap_or(0),
            found[3].parse().unwrap_or(0),
        );
        if !valid_date(y, m, d) {
            return Err(format!(
                "{}\0time data '{}.{}.{}' does not match format '%Y.%m.%d'",
                version, &found[1], &found[2], &found[3]
            ));
        }
        let today = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_secs() as i64)
            / 86400;
        Ok((version, (today - days_from_civil(y, m, d)).max(0)))
    })();
    match result {
        Ok((version, age)) => {
            let mut warnings = Vec::new();
            if age > 90 {
                warnings.push(json!({"code": "yt_dlp_outdated", "message": format!("yt-dlp {} is {} days old. Consider updating with the package manager used to install it; no update was performed.", version, age)}));
            }
            (Some(version), Some(age), warnings)
        }
        Err(problem) => {
            let (version, reason) = match problem.split_once('\0') {
                Some((version, reason)) => (Some(version.to_string()), reason.to_string()),
                None => (None, problem),
            };
            let warning = json!({"code": "yt_dlp_version_unknown", "message": format!("Could not determine yt-dlp release age ({}). Check the yt-dlp installation.", reason)});
            (version, None, vec![warning])
        }
    }
}

fn executable_paths(name: &str) -> Vec<PathBuf> {
    use std::os::unix::fs::PermissionsExt;
    let mut paths: Vec<PathBuf> = Vec::new();
    let path = std::env::var_os("PATH").unwrap_or_else(|| "/bin:/usr/bin".into());
    for directory in std::env::split_paths(&path) {
        let directory = if directory.as_os_str().is_empty() {
            PathBuf::from(".")
        } else {
            directory
        };
        let joined = std::env::current_dir()
            .unwrap_or_default()
            .join(directory)
            .join(name);
        let candidate = normalize_lexically(&joined);
        let runnable = std::fs::metadata(&candidate)
            .is_ok_and(|meta| meta.is_file() && meta.permissions().mode() & 0o111 != 0);
        if runnable && !paths.contains(&candidate) {
            paths.push(candidate);
        }
    }
    paths
}

/// `os.path.abspath`: collapses `.` and `..` without touching the disk.
fn normalize_lexically(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for part in path.components() {
        match part {
            std::path::Component::ParentDir => {
                out.pop();
            }
            std::path::Component::CurDir => {}
            other => out.push(other),
        }
    }
    out
}

/// The version of a Python ytmd script, read from its source without running it.
fn script_version(path: &Path) -> Option<String> {
    use std::io::Read;
    let mut head = Vec::new();
    std::fs::File::open(path)
        .ok()?
        .take(8000)
        .read_to_end(&mut head)
        .ok()?;
    let text = String::from_utf8_lossy(&head);
    let pattern = regex::Regex::new(r#"(?m)^VERSION = "([^"]+)""#).expect("version");
    pattern.captures(&text).map(|found| found[1].to_string())
}

pub fn doctor(args: &Args) -> Res<i32> {
    let fts = rusqlite::Connection::open_in_memory().is_ok_and(|conn| {
        conn.execute_batch("CREATE VIRTUAL TABLE test USING fts5(text)")
            .is_ok()
    });
    let ytdlp = crate::net::which("yt-dlp");
    let (version, age, mut warnings) = match &ytdlp {
        Some(binary) => ytdlp_diagnostics(binary),
        None => (None, None, Vec::new()),
    };
    let running = executable();
    let paths: Vec<(PathBuf, PathBuf, Option<String>)> = executable_paths("ytmd")
        .into_iter()
        .map(|path| {
            let resolved = store::resolve_path(&path);
            let version = script_version(&resolved);
            (path, resolved, version)
        })
        .collect();
    let distinct: std::collections::BTreeSet<&PathBuf> =
        paths.iter().map(|(_, resolved, _)| resolved).collect();
    if distinct.len() > 1 {
        warnings.push(json!({"code": "multiple_installations", "message": format!("Multiple ytmd installations are on PATH. Bare 'ytmd' selects {}; compare it with executable below before updating.", paths[0].0.display())}));
    }
    if let Some((first, resolved, first_version)) = paths.first() {
        if *resolved != running && first_version.as_deref().unwrap_or(VERSION) != VERSION {
            warnings.push(json!({"code": "stale_path_copy", "message": format!("Bare 'ytmd' is {} at {}; this process is {} at {}. Use the copy you intend, or remove the extra install.", first_version.as_deref().unwrap_or("unknown"), first.display(), VERSION, running.display())}));
        }
    }
    let ok = fts && ytdlp.is_some();
    let mut data = Map::new();
    for (key, value) in [
        ("version", Value::from(VERSION)),
        ("engine", "rust".into()),
        ("fts5", Value::Bool(fts)),
        ("yt_dlp", ytdlp.as_ref().map_or(Value::Null, |p| store::path_str(p).into())),
        ("library", store::path_str(&store::library()).into()),
        ("executable", store::path_str(&running).into()),
        (
            "ytmd_on_path",
            Value::Array(paths.iter().map(|(p, r, v)| json!({"path": store::path_str(p), "resolved": store::path_str(r), "version": v})).collect()),
        ),
        ("yt_dlp_version", version.map_or(Value::Null, Value::from)),
        ("yt_dlp_age_days", age.map_or(Value::Null, Value::from)),
        ("warnings", Value::Array(warnings.clone())),
        ("ok", Value::Bool(ok)),
    ] {
        data.insert(key.into(), value);
    }
    let mut lines: Vec<String> = data
        .iter()
        .filter(|(key, _)| !matches!(key.as_str(), "ytmd_on_path" | "warnings"))
        .map(|(key, value)| {
            let shown = match value {
                Value::Bool(true) => "True".to_string(),
                Value::Bool(false) => "False".to_string(),
                other => store::py_str(Some(other)),
            };
            format!("{}: {}", key, shown)
        })
        .collect();
    if !paths.is_empty() {
        lines.push("ytmd on PATH (in order):".into());
        for (path, resolved, version) in &paths {
            let tail = version
                .as_ref()
                .map_or(String::new(), |v| format!(" ({})", v));
            lines.push(format!(
                "  {} -> {}{}",
                path.display(),
                resolved.display(),
                tail
            ));
        }
    }
    if !warnings.is_empty() {
        lines.push("Warnings (advisory):".into());
        for warning in &warnings {
            lines.push(format!(
                "  {}: {}",
                store::py_str(warning.get("code")),
                store::py_str(warning.get("message"))
            ));
        }
    }
    output(&Value::Object(data), args, &lines.join("\n"));
    Ok(if ok { 0 } else { 1 })
}
