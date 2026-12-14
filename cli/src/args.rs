//! Command-line parsing that behaves like the Python CLI's argparse setup:
//! the same abbreviations, `--opt=value` and `-n5` forms, negative-number
//! handling, positional runs, error order and error messages. Agents depend on
//! those messages, so they are part of the interface.

use std::collections::HashMap;

#[derive(Clone, Debug)]
pub enum Val {
    S(String),
    I(i64),
    F(f64),
}

pub type Conv = fn(&str) -> Result<Val, String>;

#[derive(Clone, Copy, PartialEq)]
pub enum Kind {
    /// `store_true`
    Flag,
    /// one value
    One,
    /// `action="append"`, one value each time
    Append,
    /// `nargs="+"`
    Plus,
    /// `-h/--help`
    Help,
}

pub struct Opt {
    pub dest: &'static str,
    pub flags: &'static [&'static str],
    pub kind: Kind,
    pub conv: Option<Conv>,
    pub choices: &'static [&'static str],
    pub required: bool,
    /// Member of the `--json | --plain` mutually exclusive group.
    pub exclusive: bool,
    /// A string default from the environment, converted like a given value.
    pub env_default: Option<&'static str>,
}

#[derive(Clone, Copy, PartialEq)]
pub enum Nargs {
    One,
    Optional,
    Plus,
    Star,
}

pub struct Pos {
    pub dest: &'static str,
    pub metavar: &'static str,
    pub nargs: Nargs,
}

pub enum Item {
    O(Opt),
    P(Pos),
}

pub const fn opt(dest: &'static str, flags: &'static [&'static str], kind: Kind) -> Opt {
    Opt {
        dest,
        flags,
        kind,
        conv: None,
        choices: &[],
        required: false,
        exclusive: false,
        env_default: None,
    }
}

impl Opt {
    pub const fn conv(mut self, conv: Conv) -> Self {
        self.conv = Some(conv);
        self
    }
    pub const fn choices(mut self, choices: &'static [&'static str]) -> Self {
        self.choices = choices;
        self
    }
    pub const fn required(mut self) -> Self {
        self.required = true;
        self
    }
    pub const fn exclusive(mut self) -> Self {
        self.exclusive = true;
        self
    }
    pub const fn env_default(mut self, name: &'static str) -> Self {
        self.env_default = Some(name);
        self
    }
    fn display(&self) -> String {
        self.flags.join("/")
    }
}

pub const fn pos(dest: &'static str, nargs: Nargs) -> Pos {
    Pos {
        dest,
        metavar: dest,
        nargs,
    }
}

impl Pos {
    pub const fn metavar(mut self, metavar: &'static str) -> Self {
        self.metavar = metavar;
        self
    }
}

#[derive(Default, Debug)]
pub struct Parsed {
    values: HashMap<&'static str, Vec<Val>>,
}

impl Parsed {
    pub fn flag(&self, dest: &str) -> bool {
        self.values.contains_key(dest)
    }
    pub fn str(&self, dest: &str) -> Option<String> {
        match self.values.get(dest)?.last()? {
            Val::S(text) => Some(text.clone()),
            Val::I(value) => Some(value.to_string()),
            Val::F(value) => Some(value.to_string()),
        }
    }
    pub fn strs(&self, dest: &str) -> Vec<String> {
        self.values
            .get(dest)
            .map(|items| {
                items
                    .iter()
                    .filter_map(|item| match item {
                        Val::S(text) => Some(text.clone()),
                        _ => None,
                    })
                    .collect()
            })
            .unwrap_or_default()
    }
    pub fn int(&self, dest: &str) -> Option<i64> {
        match self.values.get(dest)?.last()? {
            Val::I(value) => Some(*value),
            _ => None,
        }
    }
    pub fn float(&self, dest: &str) -> Option<f64> {
        match self.values.get(dest)?.last()? {
            Val::F(value) => Some(*value),
            Val::I(value) => Some(*value as f64),
            _ => None,
        }
    }
}

pub enum Outcome {
    Parsed(Parsed, Vec<String>),
    Help,
}

enum Found<'a> {
    Known(&'a Opt, Option<String>),
    Unknown,
}

fn negative_number_like(arg: &str) -> bool {
    let bytes = arg.as_bytes();
    bytes.first() == Some(&b'-')
        && match bytes.get(1) {
            Some(b'.') => bytes.get(2).is_some_and(|b| b.is_ascii_digit()),
            Some(b) => b.is_ascii_digit(),
            None => false,
        }
}

/// argparse's `_parse_optional`: `None` means a positional argument.
fn parse_optional<'a>(opts: &[&'a Opt], arg: &str) -> Result<Option<Found<'a>>, String> {
    if !arg.starts_with('-') {
        return Ok(None);
    }
    if let Some(opt) = opts.iter().find(|opt| opt.flags.contains(&arg)) {
        return Ok(Some(Found::Known(opt, None)));
    }
    if arg.len() == 1 {
        return Ok(None);
    }
    if let Some((name, value)) = arg.split_once('=') {
        if let Some(opt) = opts.iter().find(|opt| opt.flags.contains(&name)) {
            return Ok(Some(Found::Known(opt, Some(value.to_string()))));
        }
    }
    if arg.starts_with("--") {
        let (prefix, explicit) = match arg.split_once('=') {
            Some((name, value)) => (name, Some(value.to_string())),
            None => (arg, None),
        };
        let mut matches: Vec<(&Opt, &str)> = Vec::new();
        for opt in opts {
            for flag in opt.flags {
                if flag.starts_with("--") && flag.starts_with(prefix) {
                    matches.push((opt, flag));
                }
            }
        }
        if matches.len() > 1 {
            let names: Vec<&str> = matches.iter().map(|(_, flag)| *flag).collect();
            return Err(format!(
                "ambiguous option: {} could match {}",
                prefix,
                names.join(", ")
            ));
        }
        if let Some((opt, _)) = matches.first() {
            return Ok(Some(Found::Known(opt, explicit)));
        }
    } else if arg.len() > 2 {
        let short = &arg[..2];
        if let Some(opt) = opts.iter().find(|opt| opt.flags.contains(&short)) {
            let rest = &arg[2..];
            let rest = rest.strip_prefix('=').unwrap_or(rest);
            return Ok(Some(Found::Known(opt, Some(rest.to_string()))));
        }
    }
    if negative_number_like(arg) || arg.contains(' ') {
        return Ok(None);
    }
    Ok(Some(Found::Unknown))
}

fn convert(opt: &Opt, raw: &str) -> Result<Val, String> {
    let value = match opt.conv {
        Some(conv) => {
            conv(raw).map_err(|message| format!("argument {}: {}", opt.display(), message))?
        }
        None => Val::S(raw.to_string()),
    };
    if !opt.choices.is_empty() && !opt.choices.contains(&raw) {
        let listed: Vec<String> = opt.choices.iter().map(|c| format!("'{}'", c)).collect();
        return Err(format!(
            "argument {}: invalid choice: {} (choose from {})",
            opt.display(),
            ytmd_core::pyjson::str_repr(raw),
            listed.join(", ")
        ));
    }
    Ok(value)
}

const HELP: Opt = opt("help", &["-h", "--help"], Kind::Help);

/// Parse one command's arguments. Errors are argparse's messages, without
/// the `ytmd: ` prefix.
pub fn parse(items: &[Item], args: &[String]) -> Result<Outcome, String> {
    let mut opts: Vec<&Opt> = vec![&HELP];
    let mut positionals: Vec<&Pos> = Vec::new();
    for item in items {
        match item {
            Item::O(opt) => opts.push(opt),
            Item::P(pos) => positionals.push(pos),
        }
    }
    let mut parsed = Parsed::default();
    let mut extras: Vec<String> = Vec::new();
    let mut next_positional = 0;
    let mut run: Vec<String> = Vec::new();
    let mut seen_exclusive: Option<&Opt> = None;
    let mut seen: Vec<&'static str> = Vec::new();
    let mut after_dashes = false;

    let flush =
        |run: &mut Vec<String>, parsed: &mut Parsed, extras: &mut Vec<String>, next: &mut usize| {
            let mut k = 0;
            while *next < positionals.len() && k < run.len() {
                let pos = positionals[*next];
                match pos.nargs {
                    Nargs::One | Nargs::Optional => {
                        parsed.values.insert(pos.dest, vec![Val::S(run[k].clone())]);
                        k += 1;
                    }
                    Nargs::Plus | Nargs::Star => {
                        parsed
                            .values
                            .insert(pos.dest, run[k..].iter().cloned().map(Val::S).collect());
                        k = run.len();
                    }
                }
                *next += 1;
            }
            extras.extend(run.drain(..).skip(k));
        };

    let classify = |arg: &str, after_dashes: bool| -> Result<Option<Found>, String> {
        if after_dashes || arg == "--" {
            return Ok(None);
        }
        parse_optional(&opts, arg)
    };

    let mut i = 0;
    while i < args.len() {
        let arg = &args[i];
        if !after_dashes && arg == "--" {
            after_dashes = true;
            i += 1;
            continue;
        }
        let found = classify(arg, after_dashes)?;
        let Some(found) = found else {
            run.push(arg.clone());
            i += 1;
            continue;
        };
        flush(&mut run, &mut parsed, &mut extras, &mut next_positional);
        let (opt, explicit) = match found {
            Found::Unknown => {
                extras.push(arg.clone());
                i += 1;
                continue;
            }
            Found::Known(opt, explicit) => (opt, explicit),
        };
        i += 1;
        // A value is any following argument that isn't an option (or "--").
        let takes_value = |index: usize| -> Result<bool, String> {
            match args.get(index) {
                Some(next) if next != "--" && !after_dashes => Ok(classify(next, false)?.is_none()),
                Some(_) => Ok(after_dashes),
                None => Ok(false),
            }
        };
        match opt.kind {
            Kind::Help => return Ok(Outcome::Help),
            Kind::Flag => {
                if let Some(value) = explicit {
                    return Err(format!(
                        "argument {}: ignored explicit argument {}",
                        opt.display(),
                        ytmd_core::pyjson::str_repr(&value)
                    ));
                }
                parsed.values.insert(opt.dest, vec![Val::I(1)]);
            }
            Kind::One | Kind::Append => {
                let raw = match explicit {
                    Some(value) => value,
                    None if takes_value(i)? => {
                        i += 1;
                        args[i - 1].clone()
                    }
                    None => {
                        return Err(format!("argument {}: expected one argument", opt.display()))
                    }
                };
                let value = convert(opt, &raw)?;
                if opt.kind == Kind::Append {
                    parsed.values.entry(opt.dest).or_default().push(value);
                } else {
                    parsed.values.insert(opt.dest, vec![value]);
                }
            }
            Kind::Plus => {
                let mut values = Vec::new();
                if let Some(value) = explicit {
                    values.push(convert(opt, &value)?);
                } else {
                    while takes_value(i)? {
                        values.push(convert(opt, &args[i])?);
                        i += 1;
                    }
                }
                if values.is_empty() {
                    return Err(format!(
                        "argument {}: expected at least one argument",
                        opt.display()
                    ));
                }
                parsed.values.insert(opt.dest, values);
            }
        }
        if opt.exclusive {
            if let Some(other) = seen_exclusive {
                if other.dest != opt.dest {
                    return Err(format!(
                        "argument {}: not allowed with argument {}",
                        opt.display(),
                        other.display()
                    ));
                }
            }
            seen_exclusive = Some(opt);
        }
        if !seen.contains(&opt.dest) {
            seen.push(opt.dest);
        }
    }
    flush(&mut run, &mut parsed, &mut extras, &mut next_positional);

    let mut missing: Vec<String> = Vec::new();
    for item in items {
        match item {
            Item::O(opt) => {
                if seen.contains(&opt.dest) {
                    continue;
                }
                if let Some(name) = opt.env_default {
                    if let Ok(value) = std::env::var(name) {
                        let value = convert(opt, &value)?;
                        parsed.values.insert(opt.dest, vec![value]);
                        continue;
                    }
                }
                if opt.required {
                    missing.push(opt.display());
                }
            }
            Item::P(pos) => {
                if matches!(pos.nargs, Nargs::One | Nargs::Plus)
                    && !parsed.values.contains_key(pos.dest)
                {
                    missing.push(pos.metavar.to_string());
                }
            }
        }
    }
    if !missing.is_empty() {
        return Err(format!(
            "the following arguments are required: {}",
            missing.join(", ")
        ));
    }
    Ok(Outcome::Parsed(parsed, extras))
}

pub enum Top {
    Help,
    Version,
    Command(String, Vec<String>, Vec<String>),
}

/// The top-level parser: `-h`, `--version`, then the command.
pub fn parse_top(argv: &[String], commands: &[&str]) -> Result<Top, String> {
    let version = opt("version", &["--version"], Kind::Flag);
    let opts = [&HELP, &version];
    let mut extras = Vec::new();
    let mut i = 0;
    let mut after_dashes = false;
    while i < argv.len() {
        let arg = &argv[i];
        if !after_dashes && arg == "--" {
            after_dashes = true;
            i += 1;
            continue;
        }
        let found = if after_dashes {
            None
        } else {
            parse_optional(&opts, arg)?
        };
        match found {
            None => {
                let command = arg.clone();
                if !commands.contains(&command.as_str()) {
                    let listed: Vec<String> = commands.iter().map(|c| format!("'{}'", c)).collect();
                    return Err(format!(
                        "argument command: invalid choice: {} (choose from {})",
                        ytmd_core::pyjson::str_repr(&command),
                        listed.join(", ")
                    ));
                }
                return Ok(Top::Command(command, argv[i + 1..].to_vec(), extras));
            }
            Some(Found::Unknown) => extras.push(arg.clone()),
            Some(Found::Known(opt, explicit)) => {
                if let Some(value) = explicit {
                    return Err(format!(
                        "argument {}: ignored explicit argument {}",
                        opt.display(),
                        ytmd_core::pyjson::str_repr(&value)
                    ));
                }
                return Ok(if opt.kind == Kind::Help {
                    Top::Help
                } else {
                    Top::Version
                });
            }
        }
        i += 1;
    }
    Err("the following arguments are required: command".to_string())
}

// ---- value types, with the Python CLI's messages ---------------------------

/// Python's `int(text)`: surrounding whitespace, a sign, `_` between digits.
pub fn py_int(text: &str) -> Option<i64> {
    let trimmed = text.trim();
    let (negative, digits) = match trimmed.as_bytes().first() {
        Some(b'-') => (true, &trimmed[1..]),
        Some(b'+') => (false, &trimmed[1..]),
        _ => (false, trimmed),
    };
    if digits.is_empty()
        || digits.starts_with('_')
        || digits.ends_with('_')
        || digits.contains("__")
    {
        return None;
    }
    let cleaned: String = digits.chars().filter(|c| *c != '_').collect();
    if !cleaned.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    let value: i64 = cleaned.parse().ok()?;
    Some(if negative { -value } else { value })
}

/// Python's `float(text)`.
pub fn py_float(text: &str) -> Option<f64> {
    let trimmed = text.trim();
    if trimmed.is_empty()
        || trimmed.contains("__")
        || trimmed.starts_with('_')
        || trimmed.ends_with('_')
    {
        return None;
    }
    let cleaned: String = trimmed.chars().filter(|c| *c != '_').collect();
    let lower = cleaned.to_ascii_lowercase();
    let unsigned = lower.trim_start_matches(['+', '-']);
    if matches!(unsigned, "inf" | "infinity" | "nan") {
        return cleaned.parse().ok().or_else(|| {
            let sign = if lower.starts_with('-') { -1.0 } else { 1.0 };
            Some(if unsigned == "nan" {
                f64::NAN
            } else {
                sign * f64::INFINITY
            })
        });
    }
    if !cleaned
        .chars()
        .all(|c| c.is_ascii_digit() || matches!(c, '.' | 'e' | 'E' | '+' | '-'))
    {
        return None;
    }
    cleaned.parse().ok()
}

/// The CLI's `seconds()`: `SS`, `MM:SS` or `HH:MM:SS`, each part a float.
pub fn seconds(value: &str) -> Option<f64> {
    let parts: Vec<&str> = value.split(':').collect();
    if parts.is_empty() || parts.len() > 3 {
        return None;
    }
    let mut numbers = Vec::new();
    for part in &parts {
        numbers.push(py_float(part)?);
    }
    if numbers.iter().any(|n| !n.is_finite() || *n < 0.0)
        || numbers.iter().skip(1).any(|n| *n >= 60.0)
    {
        return None;
    }
    Some(numbers.iter().fold(0.0, |total, n| total * 60.0 + n))
}

fn bounded(value: &str, low: i64, high: i64, message: &str) -> Result<Val, String> {
    match py_int(value) {
        Some(number) if (low..=high).contains(&number) => Ok(Val::I(number)),
        _ => Err(message.to_string()),
    }
}

pub fn positive(value: &str) -> Result<Val, String> {
    bounded(value, 1, 100, "limit must be an integer between 1 and 100")
}

pub fn add_limit(value: &str) -> Result<Val, String> {
    bounded(
        value,
        1,
        25,
        "playlist/channel --limit must be an integer between 1 and 25",
    )
}

pub fn time_arg(value: &str) -> Result<Val, String> {
    seconds(value)
        .map(Val::F)
        .ok_or_else(|| "use seconds, MM:SS or HH:MM:SS".to_string())
}

pub fn language(value: &str) -> Result<Val, String> {
    if !ytmd_core::youtube::language_pattern().is_match(value) {
        return Err("specify one language code, e.g. en or de (not a regex or 'all')".into());
    }
    if value == "all" {
        return Err("choose one language, not 'all'".into());
    }
    Ok(Val::S(value.to_string()))
}

pub fn nonnegative(value: &str) -> Result<Val, String> {
    bounded(
        value,
        0,
        1_000_000_000,
        "use a non-negative integer up to 1000000000",
    )
}

fn nonnegative_then(value: &str, low: i64, high: i64, message: &str) -> Result<Val, String> {
    match nonnegative(value)? {
        Val::I(number) if (low..=high).contains(&number) => Ok(Val::I(number)),
        _ => Err(message.to_string()),
    }
}

pub fn context(value: &str) -> Result<Val, String> {
    nonnegative_then(value, 0, 120, "context must be between 0 and 120 seconds")
}

pub fn char_budget(value: &str) -> Result<Val, String> {
    nonnegative_then(
        value,
        256,
        100_000,
        "excerpt character budget must be between 256 and 100000",
    )
}

pub fn chapter_number(value: &str) -> Result<Val, String> {
    nonnegative_then(
        value,
        1,
        10_000,
        "chapter number must be between 1 and 10000",
    )
}

pub fn map_limit(value: &str) -> Result<Val, String> {
    nonnegative_then(value, 1, 500, "map limit must be between 1 and 500")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(items: &[&str]) -> Vec<String> {
        items.iter().map(|x| x.to_string()).collect()
    }

    fn list_spec() -> Vec<Item> {
        vec![
            Item::O(opt("json", &["--json"], Kind::Flag).exclusive()),
            Item::P(pos("query", Nargs::Optional)),
            Item::O(opt("limit", &["-n", "--limit"], Kind::One).conv(positive)),
            Item::O(opt("offset", &["--offset"], Kind::One).conv(nonnegative)),
        ]
    }

    fn parsed(items: &[Item], args: &[&str]) -> (Parsed, Vec<String>) {
        match parse(items, &s(args)).unwrap() {
            Outcome::Parsed(parsed, extras) => (parsed, extras),
            Outcome::Help => panic!("help"),
        }
    }

    #[test]
    fn forms_and_errors_match_argparse() {
        let spec = list_spec();
        assert_eq!(parsed(&spec, &["-n5"]).0.int("limit"), Some(5));
        assert_eq!(parsed(&spec, &["-n=5"]).0.int("limit"), Some(5));
        assert_eq!(parsed(&spec, &["--lim=3"]).0.int("limit"), Some(3));
        assert_eq!(
            parsed(&spec, &["--limit", "2", "foo"])
                .0
                .str("query")
                .as_deref(),
            Some("foo")
        );
        assert_eq!(parsed(&spec, &["foo", "bar"]).1, vec!["bar"]);
        assert_eq!(parsed(&spec, &["-5"]).0.str("query").as_deref(), Some("-5"));
        assert_eq!(parsed(&spec, &["--c"]).1, vec!["--c"]);
        let err = |args: &[&str]| match parse(&spec, &s(args)) {
            Err(message) => message,
            _ => String::new(),
        };
        assert_eq!(err(&["-n"]), "argument -n/--limit: expected one argument");
        assert_eq!(
            err(&["-n", "0"]),
            "argument -n/--limit: limit must be an integer between 1 and 100"
        );
        assert_eq!(
            err(&["--json=1"]),
            "argument --json: ignored explicit argument '1'"
        );
        assert!(matches!(
            parse(&spec, &s(&["-h", "--limit", "x"])),
            Ok(Outcome::Help)
        ));
    }

    #[test]
    fn numbers_and_times() {
        assert_eq!(py_int(" +5 "), Some(5));
        assert_eq!(py_int("5_0"), Some(50));
        assert_eq!(py_int("5.0"), None);
        assert_eq!(seconds("1:30"), Some(90.0));
        assert_eq!(seconds("1:60"), None);
        assert_eq!(seconds("-5"), None);
        assert_eq!(seconds("inf"), None);
    }
}
