//! Numbers the way the Python CLI has them: an `int` stays an `int` and a
//! `float` stays a `float`, through arithmetic, `max`/`min` and JSON. Output
//! and evidence hashes depend on it (`60` and `60.0` are different bytes).

use serde_json::Value;
use ytmd_core::pyjson;

#[derive(Clone, Copy, Debug)]
pub enum Num {
    Int(i64),
    Float(f64),
}

impl Num {
    pub fn f(self) -> f64 {
        match self {
            Num::Int(value) => value as f64,
            Num::Float(value) => value,
        }
    }

    /// A JSON number. Booleans are not numbers here.
    pub fn from_value(value: &Value) -> Option<Num> {
        match value {
            Value::Number(number) => Some(if let Some(int) = number.as_i64() {
                Num::Int(int)
            } else {
                Num::Float(number.as_f64()?)
            }),
            _ => None,
        }
    }

    pub fn value(self) -> Value {
        match self {
            Num::Int(value) => Value::from(value),
            Num::Float(value) => pyjson::float(value),
        }
    }

    /// Python's `str(x)`.
    pub fn py_str(self) -> String {
        match self {
            Num::Int(value) => value.to_string(),
            Num::Float(value) => pyjson::float_repr(value),
        }
    }

    pub fn is_finite(self) -> bool {
        self.f().is_finite()
    }

    /// `max(a, b)`: the first argument unless the second is larger.
    pub fn max(a: Num, b: Num) -> Num {
        if b.f() > a.f() {
            b
        } else {
            a
        }
    }

    /// `min(a, b)`: the first argument unless the second is smaller.
    pub fn min(a: Num, b: Num) -> Num {
        if b.f() < a.f() {
            b
        } else {
            a
        }
    }

    pub fn add(self, other: Num) -> Num {
        match (self, other) {
            (Num::Int(a), Num::Int(b)) => Num::Int(a + b),
            _ => Num::Float(self.f() + other.f()),
        }
    }

    pub fn sub(self, other: Num) -> Num {
        match (self, other) {
            (Num::Int(a), Num::Int(b)) => Num::Int(a - b),
            _ => Num::Float(self.f() - other.f()),
        }
    }

    pub fn floor(self) -> i64 {
        match self {
            Num::Int(value) => value,
            Num::Float(value) => value.floor() as i64,
        }
    }

    pub fn ceil(self) -> i64 {
        match self {
            Num::Int(value) => value,
            Num::Float(value) => value.ceil() as i64,
        }
    }

    /// Python's `int(x)`: truncation toward zero.
    pub fn trunc(self) -> i64 {
        match self {
            Num::Int(value) => value,
            Num::Float(value) => value.trunc() as i64,
        }
    }

    /// Python truthiness: `0` and `0.0` are false.
    pub fn truthy(self) -> bool {
        self.f() != 0.0
    }

    /// `==` between numbers, as Python compares an int with a float.
    pub fn eq(self, other: Num) -> bool {
        match (self, other) {
            (Num::Int(a), Num::Int(b)) => a == b,
            _ => self.f() == other.f(),
        }
    }
}

/// Python's `==` between two JSON values: numbers compare by value (`60 == 60.0`),
/// everything else structurally.
pub fn json_eq(a: &Value, b: &Value) -> bool {
    match (Num::from_value(a), Num::from_value(b)) {
        (Some(x), Some(y)) => x.eq(y),
        _ => a == b,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn behaves_like_python() {
        assert_eq!(Num::max(Num::Int(1), Num::Float(1.0)).py_str(), "1");
        assert_eq!(Num::max(Num::Float(1.0), Num::Int(1)).py_str(), "1.0");
        assert_eq!(Num::Int(5).sub(Num::Int(15)).py_str(), "-10");
        assert_eq!(Num::Float(5.0).sub(Num::Int(15)).py_str(), "-10.0");
        assert_eq!(
            Num::min(Num::Float(300.0), Num::Int(1120)).py_str(),
            "300.0"
        );
        assert!(json_eq(&Value::from(60), &serde_json::json!(60.0)));
    }
}
