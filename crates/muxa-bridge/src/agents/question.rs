//! The questions an agent asks the user. Claude Code's `AskUserQuestion` and
//! Codex's `request_user_input` take the same input: `questions`, each with a
//! `question`, an optional `header` and `options` of `label` and `description`.

use serde_json::Value;

use super::log::{MAX_SUMMARY, MAX_TEXT, cap};

/// The first question, for a tool line.
pub fn first(input: &Value) -> Option<String> {
    let text = questions(input)?.first()?.get("question")?.as_str()?;
    Some(cap(text.lines().next().unwrap_or(""), MAX_SUMMARY))
}

/// Every question with its options, as Markdown. None when no question has text.
pub fn text(input: &Value) -> Option<String> {
    let parts: Vec<String> = questions(input)?.iter().filter_map(one).collect();
    (!parts.is_empty()).then(|| cap(&parts.join("\n\n"), MAX_TEXT))
}

fn questions(input: &Value) -> Option<&Vec<Value>> {
    input.get("questions")?.as_array()
}

fn one(q: &Value) -> Option<String> {
    let question = q.get("question")?.as_str()?.trim();
    if question.is_empty() {
        return None;
    }
    let mut out = match q.get("header").and_then(Value::as_str).map(str::trim) {
        Some(h) if !h.is_empty() => format!("**{h}**\n\n{question}"),
        _ => question.to_owned(),
    };
    for o in q
        .get("options")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        let Some(label) = o.get("label").and_then(Value::as_str) else {
            continue;
        };
        out.push_str("\n- ");
        out.push_str(label.trim());
        if let Some(d) = o.get("description").and_then(Value::as_str) {
            let d = d.trim();
            if !d.is_empty() {
                out.push_str(": ");
                out.push_str(d);
            }
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_question_with_its_options() {
        let input = serde_json::json!({"questions": [
            {"header": "LAN", "question": "How should users trust the server?",
             "options": [{"label": "Device certificate", "description": "Made on the device."},
                         {"label": "Admin certificate"}]},
            {"question": "Keep Box?", "multiSelect": true, "options": [{"label": "Yes"}]}
        ]});
        assert_eq!(
            text(&input).as_deref(),
            Some(
                "**LAN**\n\nHow should users trust the server?\n- Device certificate: Made on the device.\n- Admin certificate\n\nKeep Box?\n- Yes"
            )
        );
        assert_eq!(
            first(&input).as_deref(),
            Some("How should users trust the server?")
        );
    }

    #[test]
    fn nothing_without_a_question() {
        assert_eq!(text(&serde_json::json!({"questions": []})), None);
        assert_eq!(text(&serde_json::json!({"command": "ls"})), None);
        assert_eq!(first(&Value::Null), None);
    }
}
