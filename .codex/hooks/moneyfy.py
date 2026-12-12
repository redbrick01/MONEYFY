"""Project-local Codex checks for Flutter, shell commands and RTK."""

import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
TEST_GROUPS = {
    "transactions": (
        "test/transaction_flow_test.dart",
        "test/holding_transaction_history_test.dart",
    ),
    "portfolio": (
        "test/portfolio_allocation_color_test.dart",
        "test/target_allocation_sheet_test.dart",
    ),
}


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT)


def paths(output):
    return {os.fsdecode(name) for name in output.split(b"\0") if name}


def snapshot():
    head = git("rev-parse", "HEAD").decode().strip()
    changed = paths(git("diff", "--no-renames", "--name-only", "-z", "HEAD", "--", "*.dart"))
    changed |= paths(git("ls-files", "--others", "--exclude-standard", "-z", "--", "*.dart"))
    hashes = {}
    for name in sorted(changed):
        try:
            hashes[name] = hashlib.sha256((ROOT / name).read_bytes()).hexdigest()
        except FileNotFoundError:
            hashes[name] = None
    return head, hashes


def baseline_file(payload):
    turn = payload.get("turn_id")
    session = payload.get("session_id")
    if not turn or not session:
        return None
    key = hashlib.sha256(f"{ROOT}:{session}:{turn}".encode()).hexdigest()
    return Path(tempfile.gettempdir()) / f"moneyfy-codex-{key}.json"


def record_baseline(payload):
    filename = baseline_file(payload)
    if filename is None:
        return None
    with tempfile.NamedTemporaryFile(mode="w", dir=filename.parent, delete=False) as state:
        json.dump(snapshot(), state)
    os.replace(state.name, filename)
    return None


def selected_tests(changed):
    tests = {name for name in changed if name.startswith("test/") and name.endswith("_test.dart")}
    for feature, group in TEST_GROUPS.items():
        if any(name.startswith(f"lib/features/{feature}/") for name in changed):
            tests.update(group)
    if not tests or any(name.startswith("lib/") and not any(
        name.startswith(f"lib/features/{feature}/") for feature in TEST_GROUPS
    ) for name in changed):
        tests.add("test/widget_test.dart")
    return sorted(name for name in tests if (ROOT / name).is_file())


def run_check(command, timeout):
    try:
        result = subprocess.run(
            command, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, errors="replace", timeout=timeout, check=False,
            env={**os.environ, "CI": "true", "FLUTTER_SUPPRESS_ANALYTICS": "true"},
        )
    except subprocess.TimeoutExpired:
        return "시간 초과"
    except OSError as error:
        return str(error)
    if result.returncode == 0:
        return None
    lines = [line.strip() for line in result.stdout.splitlines() if line.strip()]
    return "\n".join(lines[-12:])[:1800] or f"종료 코드 {result.returncode}"


def verify_flutter(payload):
    filename = baseline_file(payload)
    if filename is None or payload.get("stop_hook_active"):
        return None
    try:
        old_head, before = json.loads(filename.read_text())
    except FileNotFoundError:
        return None
    filename.unlink(missing_ok=True)
    head, after = snapshot()
    absent = object()
    changed = {
        name for name in before.keys() | after.keys()
        if before.get(name, absent) != after.get(name, absent)
    }
    if old_head != head:
        changed |= paths(git("diff", "--no-renames", "--name-only", "-z", old_head, head, "--", "*.dart"))
    if not changed:
        return None
    tests = selected_tests(changed)
    problems = []
    diff_error = run_check(["git", "diff", "--check", old_head], 10)
    if diff_error:
        problems.append(f"git diff --check: {diff_error}")
    flutter = shutil.which("flutter")
    if not flutter or not tests:
        message = "MONEYFY Flutter 테스트를 실행하지 못했습니다. Flutter와 테스트 파일을 확인하세요."
        return {"systemMessage": "\n".join([message, *problems])}
    test_error = run_check([flutter, "test", "--no-pub", "--reporter", "expanded", *tests], 100)
    if test_error:
        problems.append(f"Flutter: {test_error}")
    if problems:
        return {"decision": "block", "reason": "MONEYFY 자동 검사 실패. 원인을 확인하고 결과를 사용자에게 알려주세요.\n" + "\n".join(problems)}
    return {"systemMessage": f"MONEYFY 자동 검사 통과. git diff --check 및 Flutter 테스트 파일 {len(tests)}개."}


def shell_segments(command):
    try:
        lexer = shlex.shlex(command.replace("\n", " ; "), posix=True, punctuation_chars=";&|")
        lexer.whitespace_split = True
        parts = list(lexer)
    except ValueError:
        return []
    segments = [[]]
    for part in parts:
        if part and set(part) <= set(";&|"):
            segments.append([])
        else:
            segments[-1].append(part)
    return [segment for segment in segments if segment]


def protected_action(command):
    for segment in shell_segments(command):
        words = list(segment)
        while words and (words[0] in {"command", "env", "sudo"} or re.match(r"^[A-Za-z_]\w*=", words[0])):
            words.pop(0)
        if not words:
            continue
        executable = Path(words[0]).name
        args = words[1:]
        if executable == "rtk" and args and args[0] == "git":
            executable, args = "git", args[1:]
        if executable == "git":
            while args and args[0] in {"-C", "-c", "--git-dir", "--work-tree"}:
                args = args[2:]
            args = [arg for arg in args if not arg.startswith(("--git-dir=", "--work-tree="))]
            if not args:
                continue
            action, *options = args
            if action == "push" and not {"--dry-run", "-n"}.intersection(options) and any(
                item in {"--force", "--mirror"} or item.startswith("+")
                or (item.startswith("-") and not item.startswith("--") and "f" in item[1:])
                for item in options
            ):
                return "Git 무조건 강제 푸시 또는 미러 푸시"
            if action == "reset" and "--hard" in options:
                return "Git 작업 트리 강제 초기화"
            if action == "clean":
                flags = "".join(item[1:] for item in options if item.startswith("-") and not item.startswith("--"))
                if "f" in flags and not {"--dry-run", "--interactive"}.intersection(options) and not set("ni").intersection(flags):
                    return "Git 미추적 파일 강제 삭제"
        if executable == "rm":
            options = [arg for arg in args if arg.startswith("-")]
            short_flags = "".join(arg[1:] for arg in options if not arg.startswith("--"))
            recursive = bool(set("rR").intersection(short_flags)) or "--recursive" in options
            targets = {str(Path(arg)) for arg in args if not arg.startswith("-")}
            protected = {".", "..", "*", ".git", "lib", "test", "supabase", str(ROOT)}
            if recursive and targets.intersection(protected):
                return "MONEYFY 전체 또는 핵심 디렉터리 재귀 삭제"
        if executable == "supabase" and args[:2] == ["db", "reset"] and any(
            arg == "--linked" or arg == "--db-url" or arg.startswith("--db-url=") for arg in args[2:]
        ):
            return "원격 Supabase DB 초기화"
        if executable == "psql" and re.search(r"\bDROP\s+(?:DATABASE|SCHEMA|TABLE)\b", " ".join(args), re.I):
            return "SQL 데이터베이스·스키마·테이블 삭제"
    return None


def deny(reason):
    return {"hookSpecificOutput": {
        "hookEventName": "PreToolUse", "permissionDecision": "deny",
        "permissionDecisionReason": reason,
    }}


def check_shell(payload):
    command = (payload.get("tool_input") or {}).get("command")
    if not isinstance(command, str):
        return None
    action = protected_action(command)
    if action:
        return deny(f"MONEYFY 보호 훅: {action} 명령을 차단했습니다.")
    return None


def advise_rtk(payload):
    command = (payload.get("tool_input") or {}).get("command")
    rtk = shutil.which("rtk")
    if not rtk or not isinstance(command, str):
        return None
    # Keep shell pipelines, redirected output, and exact-output commands in the caller's control.
    if re.search(r"[|&;<>\n`$]", command) or not re.match(r"^\s*(?:git\s+(?:status|log|diff)\b|rg\s|grep\s)", command):
        return None
    try:
        result = subprocess.run([rtk, "rewrite", command], cwd=ROOT, capture_output=True, text=True, timeout=3, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return None
    rewrite = result.stdout.strip()
    if result.returncode not in {0, 3} or not rewrite.startswith("rtk ") or rewrite == command:
        return None
    return deny(f"RTK로 출력 줄이기: {rewrite}\n원본 출력이 필요하면: RTK_DISABLED=1 {command.strip()}")


def main():
    handlers = {"baseline": record_baseline, "verify": verify_flutter, "protect": check_shell, "rtk": advise_rtk}
    try:
        output = handlers[sys.argv[1]](json.load(sys.stdin))
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        output = {"systemMessage": f"MONEYFY 훅을 확인하세요: {error}"}
    if output:
        print(json.dumps(output, ensure_ascii=False))


if __name__ == "__main__":
    main()
