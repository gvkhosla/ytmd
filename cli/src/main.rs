//! `ytmd` in Rust: the Python CLI's commands, flags, text and JSON output,
//! error codes and exit codes, on the shared engine.

mod args;
mod basic;
mod evidence;
mod help;
mod misc;
mod net;
mod num;
mod store;

use args::{opt, Item, Kind, Outcome, Parsed, Top};
use serde_json::Value;
use store::Error;

pub const VERSION: &str = "0.7.0";

pub const COMMANDS: [&str; 19] = [
    "discover", "digest", "add", "get", "search", "show", "read", "context", "map", "bundle",
    "verify", "import", "info", "list", "export", "rm", "skill", "doctor", "path",
];

const JSON: Item = Item::O(opt("json", &["--json"], Kind::Flag).exclusive());
const MATCH: &[&str] = &["all", "any", "phrase"];

fn spec(command: &str) -> Vec<Item> {
    use args::*;
    let mut items = vec![JSON];
    if matches!(command, "get" | "show") {
        items.push(Item::O(opt("plain", &["--plain"], Kind::Flag).exclusive()));
        items.push(Item::O(opt("start", &["--from"], Kind::One).conv(time_arg)));
        items.push(Item::O(opt("to", &["--to"], Kind::One).conv(time_arg)));
    }
    let lang_env = || {
        Item::O(
            opt("lang", &["--lang"], Kind::One)
                .conv(language)
                .env_default("YTMD_LANG"),
        )
    };
    let rest: Vec<Item> = match command {
        "discover" => vec![
            Item::O(opt("source", &["--source"], Kind::One).choices(&["hackertube"])),
            Item::O(opt("limit", &["--limit"], Kind::One).conv(add_limit)),
            Item::O(opt("unseen", &["--unseen"], Kind::Flag)),
            Item::O(opt("topic", &["--topic"], Kind::One)),
            Item::O(opt("refresh", &["--refresh"], Kind::Flag)),
        ],
        "digest" => vec![
            Item::P(pos("file", Nargs::One)),
            Item::O(opt("videos", &["--videos"], Kind::Plus).required()),
        ],
        "add" => vec![
            Item::P(pos("urls", Nargs::Plus).metavar("url")),
            lang_env(),
            Item::O(opt("force", &["--force"], Kind::Flag)),
            Item::O(opt(
                "cookies_from_browser",
                &["--cookies-from-browser"],
                Kind::One,
            )),
            Item::O(opt("limit", &["--limit"], Kind::One).conv(add_limit)),
        ],
        "get" => vec![
            Item::P(pos("url", Nargs::One)),
            lang_env(),
            Item::O(opt("force", &["--force"], Kind::Flag)),
            Item::O(opt(
                "cookies_from_browser",
                &["--cookies-from-browser"],
                Kind::One,
            )),
        ],
        "search" => vec![
            Item::P(pos("query", Nargs::Plus)),
            Item::O(opt("video", &["--video"], Kind::One)),
            Item::O(opt("channel", &["--channel"], Kind::One)),
            Item::O(opt("limit", &["-n", "--limit"], Kind::One).conv(positive)),
            Item::O(opt("match", &["--match"], Kind::One).choices(MATCH)),
            Item::O(opt("context", &["--context"], Kind::One).conv(context)),
            Item::O(opt("diverse", &["--diverse"], Kind::Flag)),
        ],
        "read" => vec![
            Item::P(pos("video", Nargs::One)),
            Item::O(opt("max_chars", &["--max-chars"], Kind::One).conv(char_budget)),
            Item::O(opt("chapter", &["--chapter"], Kind::One).conv(chapter_number)),
            Item::O(opt("start", &["--from"], Kind::One).conv(time_arg)),
            Item::O(opt("to", &["--to"], Kind::One).conv(time_arg)),
            Item::O(opt("cursor", &["--cursor"], Kind::One)),
        ],
        "context" => vec![
            Item::P(pos("video", Nargs::One)),
            Item::O(opt("max_chars", &["--max-chars"], Kind::One).conv(char_budget)),
            Item::O(opt("query", &["--query"], Kind::Append).required()),
            Item::O(opt("match", &["--match"], Kind::One).choices(MATCH)),
            Item::O(opt("context", &["--context"], Kind::One).conv(context)),
            Item::O(opt("limit", &["-n", "--limit"], Kind::One).conv(positive)),
        ],
        "map" => vec![
            Item::P(pos("video", Nargs::One)),
            Item::O(opt("max_chars", &["--max-chars"], Kind::One).conv(char_budget)),
            Item::O(opt("limit", &["-n", "--limit"], Kind::One).conv(map_limit)),
            Item::O(opt("offset", &["--offset"], Kind::One).conv(nonnegative)),
        ],
        "bundle" => vec![
            Item::P(pos("videos", Nargs::Star).metavar("video")),
            Item::O(opt("library", &["--library"], Kind::Flag)),
            Item::O(opt("query", &["--query"], Kind::Append).required()),
            Item::O(opt("match", &["--match"], Kind::One).choices(MATCH)),
            Item::O(opt("context", &["--context"], Kind::One).conv(context)),
            Item::O(opt("limit", &["-n", "--limit"], Kind::One).conv(positive)),
            Item::O(opt("max_chars", &["--max-chars"], Kind::One).conv(char_budget)),
            Item::O(opt("out", &["--out"], Kind::One)),
            Item::O(opt("overwrite", &["--overwrite"], Kind::Flag)),
        ],
        "verify" => vec![
            Item::P(pos("bundle", Nargs::One)),
            Item::O(opt("claims", &["--claims"], Kind::One)),
        ],
        "import" => vec![
            Item::P(pos("path", Nargs::One)),
            Item::O(opt("video", &["--video"], Kind::One).required()),
            Item::O(opt("title", &["--title"], Kind::One)),
            Item::O(opt("channel", &["--channel"], Kind::One)),
            Item::O(opt("lang", &["--lang"], Kind::One).conv(language)),
            Item::O(opt("duration", &["--duration"], Kind::One).conv(time_arg)),
            Item::O(opt("force", &["--force"], Kind::Flag)),
        ],
        "list" => vec![
            Item::P(pos("query", Nargs::Optional)),
            Item::O(opt("limit", &["-n", "--limit"], Kind::One).conv(positive)),
            Item::O(opt("offset", &["--offset"], Kind::One).conv(nonnegative)),
        ],
        "show" | "rm" | "info" => vec![Item::P(pos("video", Nargs::One))],
        "export" => vec![
            Item::P(pos("directory", Nargs::Optional)),
            Item::O(opt("video", &["--video"], Kind::One)),
        ],
        "skill" => vec![
            Item::O(
                opt("agent", &["--agent"], Kind::One)
                    .choices(&["shared", "pi", "codex", "claude", "all", "none"]),
            ),
            Item::O(opt("project", &["--project"], Kind::One)),
            Item::O(opt("force", &["--force"], Kind::Flag)),
            Item::O(opt("status", &["--status"], Kind::Flag)),
        ],
        _ => vec![],
    };
    items.extend(rest);
    items
}

/// What a command reads from its arguments, with the CLI's defaults applied.
pub struct Args {
    pub command: String,
    pub parsed: Parsed,
}

impl Args {
    pub fn json(&self) -> bool {
        self.parsed.flag("json")
    }
    pub fn flag(&self, name: &str) -> bool {
        self.parsed.flag(name)
    }
    pub fn str(&self, name: &str) -> Option<String> {
        self.parsed.str(name)
    }
    pub fn strs(&self, name: &str) -> Vec<String> {
        self.parsed.strs(name)
    }
    pub fn int(&self, name: &str, default: i64) -> i64 {
        self.parsed.int(name).unwrap_or(default)
    }
    pub fn opt_int(&self, name: &str) -> Option<i64> {
        self.parsed.int(name)
    }
    pub fn float(&self, name: &str) -> Option<f64> {
        self.parsed.float(name)
    }
}

/// `print(json.dumps(data, ensure_ascii=False, indent=2) if args.json else text)`
pub fn output(data: &Value, args: &Args, text: &str) {
    if args.json() {
        println!("{}", ytmd_core::pyjson::pretty(data));
    } else {
        println!("{}", text);
    }
}

fn report(error: &Error, argv: &[String]) -> i32 {
    if argv.iter().any(|arg| arg == "--json") {
        let mut map = serde_json::Map::new();
        map.insert("error".into(), error.payload());
        eprintln!("{}", ytmd_core::pyjson::compact(&Value::Object(map)));
    } else {
        eprintln!("ytmd: {}", error.message);
        if let Some(ask) = error
            .next
            .first()
            .and_then(|step| step.get("ask"))
            .and_then(Value::as_str)
        {
            eprintln!("ytmd: next: {}", ask);
        }
    }
    if error.code == "usage" {
        2
    } else {
        1
    }
}

fn run(argv: &mut Vec<String>) -> Result<i32, Error> {
    if argv.is_empty() {
        print!("{}", help::MAIN);
        return Ok(0);
    }
    if argv[0] == "help" {
        argv.remove(0);
        argv.push("--help".into());
    }
    if argv[0].starts_with("https://") || argv[0].starts_with("http://") || store::is_id(&argv[0]) {
        argv.insert(0, "add".into());
    }
    let usage = |message: String| Error::new("usage", message);
    let (command, rest, mut extras) = match args::parse_top(argv, &COMMANDS).map_err(usage)? {
        Top::Help => {
            print!("{}", help::MAIN);
            return Ok(0);
        }
        Top::Version => {
            println!("ytmd {}", VERSION);
            return Ok(0);
        }
        Top::Command(command, rest, extras) => (command, rest, extras),
    };
    let parsed = match args::parse(&spec(&command), &rest).map_err(usage)? {
        Outcome::Help => {
            print!("{}", help::command(&command));
            return Ok(0);
        }
        Outcome::Parsed(parsed, more) => {
            extras.extend(more);
            parsed
        }
    };
    if !extras.is_empty() {
        return Err(usage(format!(
            "unrecognized arguments: {}",
            extras.join(" ")
        )));
    }
    let args = Args {
        command: command.clone(),
        parsed,
    };
    basic::dispatch(&args)
}

fn main() {
    let mut argv: Vec<String> = std::env::args().skip(1).collect();
    let original = argv.clone();
    let code = match run(&mut argv) {
        Ok(code) => code,
        Err(error) => report(&error, &original),
    };
    std::process::exit(code);
}
