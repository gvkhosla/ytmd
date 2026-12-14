//! Debug CLI: one JSON request per argument or on stdin, one JSON response out.
//! This is a development and parity-testing tool; the app never shells out to it.

use std::io::Read;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let request = if args.is_empty() {
        let mut buffer = String::new();
        if std::io::stdin().read_to_string(&mut buffer).is_err() {
            eprintln!("ytmd-core: could not read the request from stdin");
            std::process::exit(2);
        }
        buffer
    } else {
        args.join(" ")
    };
    let response = ytmd_core::call(&request);
    if std::env::var_os("YTMD_CORE_PRETTY").is_some() {
        let value: serde_json::Value =
            serde_json::from_str(&response).unwrap_or(serde_json::Value::Null);
        if value["ok"] == serde_json::Value::Bool(true) {
            println!("{}", ytmd_core::api::describe(&value["data"]));
            std::process::exit(0);
        }
        eprintln!(
            "{}",
            serde_json::to_string_pretty(&value["error"]).unwrap_or_default()
        );
        std::process::exit(1);
    }
    println!("{}", response);
    let value: serde_json::Value =
        serde_json::from_str(&response).unwrap_or(serde_json::Value::Null);
    if value["ok"] != serde_json::Value::Bool(true) {
        std::process::exit(1);
    }
}
