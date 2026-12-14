//! JSON text exactly as Python's `json.dumps` writes it.
//!
//! The library format is defined by bytes, not just values: `cues_json` is
//! hashed into every evidence reference, and read cursors are base64 of a JSON
//! document. So the engine writes stored JSON, and the CLI prints JSON, the way
//! the Python CLI did: Python float `repr`, `", "`/`": "` separators (or
//! `","`/`": "` with an indent), `ensure_ascii` on or off, optional key sorting.

use serde_json::{Map, Number, Value};

#[derive(Clone, Copy)]
pub struct Style {
    pub indent: Option<usize>,
    pub item_separator: &'static str,
    pub key_separator: &'static str,
    pub sort_keys: bool,
    pub ensure_ascii: bool,
}

/// `json.dumps(value, ensure_ascii=False)`: one line, `", "` and `": "`.
pub const COMPACT: Style = Style {
    indent: None,
    item_separator: ", ",
    key_separator: ": ",
    sort_keys: false,
    ensure_ascii: false,
};

/// `json.dumps(value, ensure_ascii=False, indent=2)`.
pub const PRETTY: Style = Style {
    indent: Some(2),
    item_separator: ",",
    key_separator: ": ",
    sort_keys: false,
    ensure_ascii: false,
};

/// `json.dumps(value, separators=(",", ":"))`, as read cursors use.
pub const TIGHT: Style = Style {
    indent: None,
    item_separator: ",",
    key_separator: ":",
    sort_keys: false,
    ensure_ascii: true,
};

/// `json.dumps(value)` with Python's defaults (ASCII escapes).
pub const DEFAULT: Style = Style {
    indent: None,
    item_separator: ", ",
    key_separator: ": ",
    sort_keys: false,
    ensure_ascii: true,
};

pub fn dumps(value: &Value, style: Style) -> String {
    let mut out = String::new();
    write_value(&mut out, value, style, 0);
    out
}

pub fn compact(value: &Value) -> String {
    dumps(value, COMPACT)
}

pub fn pretty(value: &Value) -> String {
    dumps(value, PRETTY)
}

/// Python's `repr(float)`: the shortest digits that round-trip, positional for
/// exponents −4…15, otherwise `1e-05` / `1.5e+16`, and always a `.0` on
/// integral positional values.
pub fn float_repr(value: f64) -> String {
    if value.is_nan() {
        return "NaN".to_string();
    }
    if value.is_infinite() {
        return if value > 0.0 { "Infinity" } else { "-Infinity" }.to_string();
    }
    if value == 0.0 {
        return if value.is_sign_negative() {
            "-0.0"
        } else {
            "0.0"
        }
        .to_string();
    }
    let formatted = format!("{:e}", value);
    let (mantissa, exponent) = formatted.split_once('e').expect("exponent");
    let exponent: i32 = exponent.parse().expect("exponent digits");
    let (negative, mantissa) = match mantissa.strip_prefix('-') {
        Some(rest) => (true, rest),
        None => (false, mantissa),
    };
    let digits: String = mantissa.chars().filter(|c| *c != '.').collect();
    let mut out = String::new();
    if negative {
        out.push('-');
    }
    if (-4..16).contains(&exponent) {
        if exponent >= 0 {
            let whole = exponent as usize + 1;
            if digits.len() <= whole {
                out.push_str(&digits);
                out.push_str(&"0".repeat(whole - digits.len()));
                out.push_str(".0");
            } else {
                out.push_str(&digits[..whole]);
                out.push('.');
                out.push_str(&digits[whole..]);
            }
        } else {
            out.push_str("0.");
            out.push_str(&"0".repeat((-exponent - 1) as usize));
            out.push_str(&digits);
        }
    } else {
        out.push_str(&digits[..1]);
        if digits.len() > 1 {
            out.push('.');
            out.push_str(&digits[1..]);
        }
        out.push('e');
        out.push(if exponent < 0 { '-' } else { '+' });
        out.push_str(&format!("{:02}", exponent.abs()));
    }
    out
}

/// `str(number)` in Python: ints print plainly, floats use `repr`.
pub fn number_str(number: &Number) -> String {
    if number.is_f64() {
        float_repr(number.as_f64().unwrap_or(0.0))
    } else {
        number.to_string()
    }
}

/// A float that SQLite stored in an INTEGER-affinity column comes back as an
/// integer when it is integral. Python sees that integer; so must we.
pub fn sqlite_number(value: f64) -> Value {
    if value.is_finite() && value.fract() == 0.0 && value.abs() < 9.007_199_254_740_992e15 {
        Value::from(value as i64)
    } else {
        float(value)
    }
}

/// A float JSON value (never an integer), as Python floats are.
pub fn float(value: f64) -> Value {
    Number::from_f64(value)
        .map(Value::Number)
        .unwrap_or(Value::Null)
}

pub fn escape_string(out: &mut String, text: &str, ensure_ascii: bool) {
    out.push('"');
    for c in text.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0c}' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c if ensure_ascii && (c as u32) > 0x7e => {
                let mut units = [0u16; 2];
                for unit in c.encode_utf16(&mut units) {
                    out.push_str(&format!("\\u{:04x}", unit));
                }
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

fn newline(out: &mut String, style: Style, depth: usize) {
    if let Some(indent) = style.indent {
        out.push('\n');
        out.push_str(&" ".repeat(indent * depth));
    }
}

fn write_value(out: &mut String, value: &Value, style: Style, depth: usize) {
    match value {
        Value::Null => out.push_str("null"),
        Value::Bool(true) => out.push_str("true"),
        Value::Bool(false) => out.push_str("false"),
        Value::Number(number) => out.push_str(&number_str(number)),
        Value::String(text) => escape_string(out, text, style.ensure_ascii),
        Value::Array(items) => {
            if items.is_empty() {
                out.push_str("[]");
                return;
            }
            out.push('[');
            for (index, item) in items.iter().enumerate() {
                if index > 0 {
                    out.push_str(style.item_separator);
                }
                newline(out, style, depth + 1);
                write_value(out, item, style, depth + 1);
            }
            newline(out, style, depth);
            out.push(']');
        }
        Value::Object(map) => write_object(out, map, style, depth),
    }
}

fn write_object(out: &mut String, map: &Map<String, Value>, style: Style, depth: usize) {
    if map.is_empty() {
        out.push_str("{}");
        return;
    }
    let mut entries: Vec<(&String, &Value)> = map.iter().collect();
    if style.sort_keys {
        entries.sort_by(|a, b| a.0.cmp(b.0));
    }
    out.push('{');
    for (index, (key, item)) in entries.into_iter().enumerate() {
        if index > 0 {
            out.push_str(style.item_separator);
        }
        newline(out, style, depth + 1);
        escape_string(out, key, style.ensure_ascii);
        out.push_str(style.key_separator);
        write_value(out, item, style, depth + 1);
    }
    newline(out, style, depth);
    out.push('}');
}

/// Python's `repr(str)` for messages such as `No saved video matches 'x'.`
pub fn str_repr(text: &str) -> String {
    let quote = if text.contains('\'') && !text.contains('"') {
        '"'
    } else {
        '\''
    };
    let mut out = String::new();
    out.push(quote);
    for c in text.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if c == quote => {
                out.push('\\');
                out.push(c);
            }
            c if (c as u32) < 0x20 || c as u32 == 0x7f => {
                out.push_str(&format!("\\x{:02x}", c as u32))
            }
            c => out.push(c),
        }
    }
    out.push(quote);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn floats_match_python_repr() {
        for (value, expected) in [
            (0.0, "0.0"),
            (60.0, "60.0"),
            (1.5, "1.5"),
            (0.1, "0.1"),
            (0.0001, "0.0001"),
            (0.00001, "1e-05"),
            (1e15, "1000000000000000.0"),
            (1e16, "1e+16"),
            (1.5e16, "1.5e+16"),
            (-2.25, "-2.25"),
            (123.456, "123.456"),
            (-12.776178571428572, "-12.776178571428572"),
        ] {
            assert_eq!(float_repr(value), expected, "{}", value);
        }
    }

    #[test]
    fn layouts_match_python() {
        let value = json!({"a": [1, 2.0, "é"], "b": {}, "c": []});
        assert_eq!(compact(&value), r#"{"a": [1, 2.0, "é"], "b": {}, "c": []}"#);
        assert_eq!(
            dumps(&value, DEFAULT),
            r#"{"a": [1, 2.0, "\u00e9"], "b": {}, "c": []}"#
        );
        assert_eq!(
            pretty(&value),
            "{\n  \"a\": [\n    1,\n    2.0,\n    \"é\"\n  ],\n  \"b\": {},\n  \"c\": []\n}"
        );
        assert_eq!(
            dumps(&json!({"v": 1, "x": [0, 0]}), TIGHT),
            r#"{"v":1,"x":[0,0]}"#
        );
    }

    #[test]
    fn strings_escape_like_python() {
        let mut out = String::new();
        escape_string(&mut out, "a\"b\\c\n\u{1}😀", true);
        assert_eq!(out, r#""a\"b\\c\n\u0001\ud83d\ude00""#);
        assert_eq!(str_repr("it's"), "\"it's\"");
        assert_eq!(str_repr("abc"), "'abc'");
    }
}
