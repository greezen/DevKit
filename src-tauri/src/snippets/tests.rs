use super::*;
use std::time::Duration;

fn text(trigger: &str) -> StoredSnippet {
    StoredSnippet {
        id: String::new(),
        name: trigger.into(),
        trigger: trigger.into(),
        kind: "text".into(),
        body: "已保存\n".into(),
        enabled: true,
    }
}

#[test]
fn stored_entries_round_trip_after_restart_and_failed_edits_leave_original_bytes() {
    let folder = tempfile::tempdir().unwrap();
    let dir = folder.path();
    assert!(read_from(dir).unwrap().is_empty());
    let first = save_to(dir, text(":today")).unwrap();
    assert!(uuid::Uuid::parse_str(&first.id).is_ok());
    assert_eq!(read_from(dir).unwrap(), std::slice::from_ref(&first));
    assert_eq!(
        render_from(dir, &first.id, None, || true).unwrap(),
        first.body
    );
    let file = dir.join("snippets.json");
    let original = fs::read(&file).unwrap();
    for trigger in [":today", ":to", ":todayPlus", "today", ":中", ":a b"] {
        assert!(save_to(dir, text(trigger)).is_err());
        assert_eq!(fs::read(&file).unwrap(), original);
    }
    let mut replacement = first.clone();
    replacement.enabled = false;
    save_to(dir, replacement).unwrap();
    assert!(render_from(dir, &first.id, None, || true)
        .unwrap_err()
        .contains("停用"));
    save_to(dir, text(":to")).unwrap();
    let error = save_to(dir, first.clone()).unwrap_err();
    assert!(error.contains(":to") && error.contains(":today"));
    remove_from(dir, &first.id).unwrap();
    assert!(render_from(dir, &first.id, None, || true)
        .unwrap_err()
        .contains("不存在"));
}

#[test]
fn fullwidth_triggers_are_canonical_across_save_load_and_collisions() {
    let folder = tempfile::tempdir().unwrap();
    let dir = folder.path();
    let mut raw = text("：ＳiＧ－１＿２");
    raw.id = "existing".into();
    raw.body = raw.trigger.clone();
    fs::write(
        dir.join("snippets.json"),
        serde_json::to_vec(&[&raw]).unwrap(),
    )
    .unwrap();
    assert_eq!(read_from(dir).unwrap()[0].trigger, ":SiG-1_2");
    assert_eq!(
        render_from(dir, &raw.id, Some(":SiG-1_2"), || true).unwrap(),
        raw.body
    );
    assert!(save_to(dir, text(":ＳiG-１_2"))
        .unwrap_err()
        .contains("已被使用"));
    assert!(save_to(dir, text("：ＳiＧ")).unwrap_err().contains("前缀"));
    assert_eq!(save_to(dir, text("：ｓiｇ")).unwrap().trigger, ":sig");
    for other in ["：Ⓐ", "：K", "：①", "：ﬂ", "：中"] {
        assert!(save_to(dir, text(other)).is_err());
    }
}

#[test]
fn invalid_existing_state_is_reported_without_overwriting_it() {
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("snippets.json");
    for content in [
        "[invalid",
        r#"[{"id":"x","name":"bad","trigger":"bad","kind":"text","body":"","enabled":true}]"#,
    ] {
        fs::write(&file, content).unwrap();
        assert!(read_from(dir.path()).is_err());
        assert!(save_to(dir.path(), text(":ok")).is_err());
        assert_eq!(fs::read_to_string(&file).unwrap(), content);
    }
}

#[test]
fn writers_with_independent_handles_preserve_each_others_edits() {
    let dir = tempfile::tempdir().unwrap();
    std::thread::scope(|scope| {
        for i in 0..24 {
            let path = dir.path();
            scope.spawn(move || save_to(path, text(&format!(":t{i:02}"))).unwrap());
        }
    });
    assert_eq!(read_from(dir.path()).unwrap().len(), 24);
}

#[test]
fn rejects_repeated_ids_invalid_types_and_excessive_content() {
    let mut entry = text(":a");
    entry.id = "same".into();
    let mut other = entry.clone();
    other.trigger = ":b".into();
    assert!(validate(&[entry.clone(), other])
        .unwrap_err()
        .contains("ID"));
    entry.kind = "unknown".into();
    assert!(validate(std::slice::from_ref(&entry)).is_err());
    entry.kind = "text".into();
    entry.body = "a".repeat(MAX_BODY_BYTES + 1);
    assert!(validate(&[entry]).is_err());
}

#[test]
fn saved_javascript_and_python_preserve_unicode_and_trailing_whitespace() {
    let folder = tempfile::tempdir().unwrap();
    let mut entry = text(":run");
    // Exercise both newline conventions without relying on the interpreter's platform default.
    for (kind, body, expected) in [
        (
            "javascript",
            "process.stdout.write('你好 🦦  \\n')",
            "你好 🦦  \n",
        ),
        ("python", "print('你好 🦦  ', end='')", "你好 🦦  "),
        (
            "python",
            r#"import sys; sys.stdout.buffer.write("你好  \r\n".encode("utf-8"))"#,
            "你好  \r\n",
        ),
    ] {
        entry.kind = kind.into();
        entry.body = body.into();
        entry = save_to(folder.path(), entry).unwrap();
        assert_eq!(
            render_from(folder.path(), &entry.id, None, || true).unwrap(),
            expected
        );
    }
}

#[test]
fn saved_php_files_and_templates_preserve_stdout() {
    let folder = tempfile::tempdir().unwrap();
    let mut entry = text(":php");
    entry.kind = "php".into();
    for (body, expected) in [
        (
            "<?php\ndeclare(strict_types=1); echo basename(__FILE__), ' 中文  ';",
            "snippet.php 中文  ",
        ),
        ("Hello <?= '世界' ?>!", "Hello 世界!"),
        ("<?PHP\techo '你好';", "你好"),
    ] {
        entry.body = body.into();
        entry = save_to(folder.path(), entry).unwrap();
        let result = render_from(folder.path(), &entry.id, Some(":php"), || true).unwrap();
        assert_eq!(result, expected);
    }
}

#[test]
fn php_reports_missing_tags_syntax_errors_and_nonzero_exit() {
    for body in [
        "echo '源代码';",
        "<?phpx echo '源代码';",
        "<?php/*x*/ echo 1;",
    ] {
        let err = runner::run("php", body).unwrap_err();
        assert!(err.contains("缺少开始标签"), "{err}");
    }
    let err = runner::run("php", "<?php echo ;").unwrap_err();
    assert!(
        err.contains("脚本执行失败") && err.contains("syntax error"),
        "{err}"
    );
    let err = runner::run(
        "php",
        "<?php echo '忽略输出'; fwrite(STDERR, '失败说明'); exit(12);",
    )
    .unwrap_err();
    assert!(
        err.contains("失败说明") && !err.contains("忽略输出"),
        "{err}"
    );
}

#[test]
fn process_errors_timeout_non_utf8_and_output_limits_surface() {
    let short = Duration::from_millis(300);
    let timeout =
        runner::run_with_timeout("javascript", "setTimeout(() => {}, 9000)", short).unwrap_err();
    assert!(timeout.contains("超时"), "{timeout}");
    for (body, fragment) in [
        (
            "process.stderr.write('测试错误');process.exitCode = 12",
            "测试错误",
        ),
        ("process.stdout.write(Buffer.from([255]))", "UTF-8"),
        ("process.stdout.write('x'.repeat(300000))", "标准输出超过"),
        (
            "process.stderr.write('x'.repeat(300000))",
            "标准错误输出超过",
        ),
    ] {
        let err = runner::run("javascript", body).unwrap_err();
        assert!(err.contains(fragment), "{err}");
    }
}

#[test]
fn a_background_child_cannot_write_after_its_parent_exits() {
    let dir = tempfile::tempdir().unwrap();
    let sentinel = dir.path().join("orphan_was_still_alive");
    let child_source = format!(
        "setTimeout(() => require('fs').writeFileSync({}, 'bad'), 400)",
        serde_json::to_string(&sentinel).unwrap()
    );
    let source = format!(
        "require('child_process').spawn(process.execPath, ['-e', {}], {{stdio:'ignore'}}).unref()",
        serde_json::to_string(&child_source).unwrap()
    );
    runner::run("javascript", &source).unwrap();
    std::thread::sleep(Duration::from_millis(800));
    assert!(!sentinel.exists());
}

#[cfg(unix)]
#[test]
fn posix_shell_uses_script_file_and_preserves_stdout() {
    let result = runner::run("shell", "printf '%s' 'hello; $HOME 中文'").unwrap();
    assert_eq!(result, "hello; $HOME 中文");
}

#[cfg(windows)]
#[test]
fn windows_shell_and_powershell_execute_their_own_script_formats() {
    let result = runner::run("shell", "@echo hello").unwrap();
    assert_eq!(result.trim_end(), "hello");
    let result = runner::run("powershell", "[Console]::Write('测试')").unwrap();
    assert_eq!(result, "测试");
}

#[test]
fn an_expired_match_cannot_run_a_renamed_script() {
    let dir = tempfile::tempdir().unwrap();
    let mut entry = save_to(dir.path(), text(":old")).unwrap();
    let sentinel = dir.path().join("ran");
    entry.trigger = ":new".into();
    entry.kind = "javascript".into();
    entry.body = format!(
        "require('fs').writeFileSync({}, 'yes')",
        serde_json::to_string(&sentinel).unwrap()
    );
    save_to(dir.path(), entry.clone()).unwrap();
    for (trigger, valid) in [(":old", true), (":new", false)] {
        assert!(render_from(dir.path(), &entry.id, Some(trigger), || valid).is_err());
        assert!(!sentinel.exists());
    }
    render_from(dir.path(), &entry.id, Some(":new"), || true).unwrap();
    assert_eq!(fs::read_to_string(sentinel).unwrap(), "yes");
}
