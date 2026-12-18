#!/usr/bin/env python3
"""Run one already-granted simulator job, silent, and restore only what it changed.

The coordinator assigns leases separately. This runner never writes ownership.
The shared preference lock protects the read/modify/write across independent jobs.
Nothing plays out loud: a job's guest audio goes to a muted host output that is not
the Mac's default, or, when there is none, audio cases run only on a build that has
proved its own voice silent; see `silence_audio`.
"""
import argparse
import contextlib
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import signal
import subprocess
import sys
import tempfile
import threading
import time


def atomic_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(dir=path.parent, prefix=".job-")
    with os.fdopen(fd, "w") as stream:
        json.dump(value, stream, indent=2)
        stream.write("\n")
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(temporary, path)


def stamp():
    return datetime.datetime.now(datetime.timezone.utc).isoformat()


@contextlib.contextmanager
def preference_lock(registry):
    with open(Path(registry).parent / "simulator-preferences.lock", "a") as stream:
        fcntl.flock(stream, fcntl.LOCK_EX)
        yield


def device_preferences(device):
    data = subprocess.check_output(["defaults", "export", "com.apple.iphonesimulator", "-"])
    return plistlib.loads(data).get("DevicePreferences", {}).get(device, {}).copy()


def write_device_preferences(device, value):
    # -dict-add changes only this UUID, not the entire shared DevicePreferences map.
    subprocess.run(["defaults", "write", "com.apple.iphonesimulator", "DevicePreferences",
                    "-dict-add", device, plistlib.dumps(value).decode()], check=True)


def keyboard_snapshot(device):
    value = device_preferences(device)
    return {"present": "ConnectHardwareKeyboard" in value,
            "value": value.get("ConnectHardwareKeyboard")}


def set_keyboard(device, snapshot):
    value = device_preferences(device)
    if snapshot["present"]:
        value["ConnectHardwareKeyboard"] = snapshot["value"]
    else:
        value.pop("ConnectHardwareKeyboard", None)
    write_device_preferences(device, value)
    actual = keyboard_snapshot(device)
    if actual != snapshot or type(actual["value"]) is not type(snapshot["value"]):
        raise RuntimeError("Keyboard preference did not round-trip exactly")


def wait_for_runner_exit(device, timeout=30):
    """Do not restore device state while a native runner is still alive."""
    deadline = time.monotonic() + timeout
    while True:
        processes = subprocess.check_output(["ps", "-axo", "pid=,command="], text=True).splitlines()
        live = [line for line in processes if "/Devices/" + device + "/" in line
                and "/LeafReaderUITests-Runner.app/" in line]
        if not live:
            return
        if time.monotonic() >= deadline:
            raise RuntimeError("Native runner still alive; retain the lease and investigate: " + str(live))
        time.sleep(0.25)


def clipboard_probe_token(spec):
    """Opt-in check: Copy tests in normal jobs must be free to change the clipboard."""
    if not spec.get("clipboard_probe", False):
        return None
    return (spec["slot"] + "-" + spec["test_runner_env"]["LEAF_ISOLATION_RUN"]).encode()


# ---------------------------------------------------------------------------
# Silent audio. The simulator's guest output normally follows the Mac's default
# output (often the owner's headphones). Each job routes its own device to a
# host output that is neither the default nor the alert output, mutes only that
# output, and restores both at the end. Jobs on several slots share one muted
# output through a holder count in build/simulator-audio.json next to the
# registry: the first holder records the original mute, the last one restores it.
#
# When no such output exists, nothing on the Mac is touched. An audio case then
# runs only if Leaf itself is silent in test runs: the source under test has the
# rule at every place that makes sound, and the built app has just passed
# SILENCE_PROOF on the leased device. Those cases render speech to memory and
# play nothing. Anything missing, skipped or failed refuses the job.

APP_BUNDLE = "com.weizhao.leafreader"
AUDIO_TOOL_SOURCE = Path(__file__).resolve().with_name("simulator_audio.m")
# Cases that play speech or sound. Class- or target-level identifiers may
# contain one, so they count as audio too.
AUDIO_CASE = re.compile(r"Listen|Narrat|Speech|Speak|Spoken|Voice|Kokoro|NowPlaying|Player|ReaderControlFrames|Audio|Sound",
                        re.IGNORECASE)
SIM_DEFAULT_ROUTE = "__sim__hostUseSystemDefaultDeviceUID"
SILENCE_RULE = "LeafReader/UITesting/SilentTestAudio.swift"
SILENCE_PROOF = ["LeafReaderTests/SilentTestAudioTests/" + name for name in (
    "testListenRendersOnlySilenceInEnglish", "testListenRendersOnlySilenceInChinese",
    "testVoiceNotesPlayAtVolumeZero", "testTheRuleHoldsInUnitAndUITestsAndNowhereElse")]
# What the app may make sound with, if it goes through the rule; everything else is unknown to it.
RULED_SOUND = re.compile(r"\b(?:AVSpeechUtterance|AVAudioPlayer)(?:\.init)?\(")
OTHER_SOUND = re.compile(r"\b(?:AVPlayer|AVQueuePlayer|AVPlayerItem|AVAudioPlayerNode|AVMIDIPlayer|AVAudioUnitSampler|"
                         r"AudioServicesPlay\w+|AudioQueueStart|UNNotificationSound|NSSpeechSynthesizer)\b")


class AudioRefused(RuntimeError):
    """An audio case could be audible: no silent, non-default output, and no proof that Leaf is silent."""


def audio_tool():
    """Compile the helper once per source revision into this checkout's build folder."""
    source = AUDIO_TOOL_SOURCE.read_bytes()
    digest = hashlib.sha256(source).hexdigest()[:16]
    tool = AUDIO_TOOL_SOURCE.parent.parent / "build" / "simulator-audio" / digest / "simulator_audio"
    if not tool.exists():
        tool.parent.mkdir(parents=True, exist_ok=True)
        temporary = tool.with_name(".simulator_audio-%d" % os.getpid())
        subprocess.run(["xcrun", "clang", "-fobjc-arc", "-framework", "Foundation", "-framework", "CoreAudio",
                        str(AUDIO_TOOL_SOURCE), "-o", str(temporary)], check=True, timeout=120)
        os.replace(temporary, tool)
    return str(tool)


def audio_call(*arguments):
    output = subprocess.check_output([audio_tool(), *arguments], text=True, timeout=30)
    return json.loads(output)


def host_outputs():
    return audio_call("hosts")


def set_host_mute(uid, mute):
    result = audio_call("mute", uid, "1" if mute else "0")
    if result.get("mute") is not mute:
        raise RuntimeError("Host output %s did not take mute=%s" % (uid, mute))


def guest_route(device):
    return audio_call("route", device)


def set_guest_route(device, uid):
    return audio_call("route", device, uid or SIM_DEFAULT_ROUTE)


def job_has_audio_cases(spec):
    if "audio" in spec:  # explicit declaration wins: true or false
        return bool(spec["audio"])
    tests = spec.get("tests") or []
    if not tests:
        return True  # the whole scheme runs, Listen included
    return any(identifier.count("/") < 2 or AUDIO_CASE.search(identifier) for identifier in tests)


def choose_silent_output(outputs, preferred=None):
    """A host output that can be muted and is not the Mac's default or alert output."""
    usable = [output for output in outputs if output.get("mute_settable")
              and not output.get("default") and not output.get("system_default")]
    for output in usable:
        if output["uid"] == preferred:
            return output
    usable.sort(key=lambda output: output.get("transport") != "bltn")  # built-in speakers first
    return usable[0] if usable else None


@contextlib.contextmanager
def audio_state(registry):
    """Lock and load the shared holder record; the body edits it in place."""
    root = Path(registry).parent
    with open(root / "simulator-audio.lock", "a") as stream:
        fcntl.flock(stream, fcntl.LOCK_EX)
        path = root / "simulator-audio.json"
        state = json.loads(path.read_text()) if path.exists() else {}
        state.setdefault("outputs", {})
        yield state
        atomic_json(path, state)


def process_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def prune_holders(state, outputs):
    """Drop holders whose runner died; restore an output nobody holds any more."""
    present = {output["uid"]: output for output in outputs}
    for uid, record in list(state["outputs"].items()):
        record["holders"] = {key: value for key, value in record.get("holders", {}).items()
                             if process_alive(value.get("pid", 0))}
        if not record["holders"]:
            original = bool(record.get("original_mute"))
            # An output that has become the Mac's default is never muted, not even to restore it.
            now_default = uid in present and (present[uid].get("default") or present[uid].get("system_default"))
            if uid in present and present[uid].get("mute") is not original and not (original and now_default):
                set_host_mute(uid, original)
            del state["outputs"][uid]


def acquire_silent_output(spec, holder):
    """Mute a non-default output for this job and register as one of its holders."""
    with audio_state(spec["registry"]) as state:
        outputs = host_outputs()
        prune_holders(state, outputs)
        outputs = host_outputs()
        held = next(iter(state["outputs"]), None)
        target = choose_silent_output(outputs, preferred=held)
        if target is None:
            return None, outputs
        record = state["outputs"].setdefault(target["uid"], {
            "name": target["name"], "original_mute": bool(target.get("mute")), "holders": {}})
        record["holders"][holder] = {"pid": os.getpid(), "device": spec["device_uuid"],
                                     "slot": spec["slot"], "since": stamp()}
        # Mute before routing, so there is no moment with sound on that output.
        set_host_mute(target["uid"], True)
        return target, outputs


def release_silent_output(registry, uid, holder):
    """Leave the holder list; the last holder puts the original mute back."""
    with audio_state(registry) as state:
        record = state["outputs"].get(uid)
        if record is None:
            return "not held"
        record["holders"].pop(holder, None)
        outputs = host_outputs()
        prune_holders(state, outputs)
        if uid in state["outputs"]:
            return "still held by " + ", ".join(sorted(state["outputs"][uid]["holders"]))
        return "restored"


def boot_device(device):
    """Routing needs a booted device; xcodebuild then reuses it."""
    listing = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "-j"], text=True))
    state = next((entry.get("state") for entries in listing["devices"].values()
                  for entry in entries if entry["udid"] == device), None)
    if state != "Booted":
        subprocess.run(["xcrun", "simctl", "boot", device], check=True, timeout=300)
    subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], check=True, timeout=600,
                   stdout=subprocess.DEVNULL)
    return state


def silent_rule_problem(worktree):
    """Why the source under test may be audible, or None. The lease guard has already
    proved that the tracked files equal the leased head."""
    root = Path(worktree)
    def code(path):  # a commented-out call is not a call
        text = re.sub(r"/\*.*?\*/", "", (root / path).read_text(encoding="utf-8"), flags=re.DOTALL)
        return re.sub(r"(?m)(?<!:)//.*$", "", text)
    listed = subprocess.check_output(["git", "ls-files", "-z", "--", "LeafReader", "LeafReaderTests", "LeafReaderUITests"],
                                     cwd=root, text=True).split("\0")
    files = [name for name in listed if name.endswith(".swift")]
    if SILENCE_RULE not in files:
        return "this source has no silent test rule (%s)" % SILENCE_RULE
    ruled = 0
    for name in files:
        text = code(name)
        if name != SILENCE_RULE and OTHER_SOUND.search(text):
            return "%s makes sound in a way the silent test rule does not cover" % name
        if name.startswith("LeafReader/"):
            makers = len(RULED_SOUND.findall(text))
            ruled += makers
            if makers > text.count("SilentTestAudio.apply(to:"):
                return "%s makes sound without the silent test rule" % name
        elif re.search(r"[sS]ynthesizer\w*(?:\(\))?[?!]?\.speak\(", text) or ("AVAudioPlayer(" in text and ".play()" in text):
            return "%s plays sound itself, without the silent test rule" % name
        if name.startswith("LeafReaderUITests/") and "XCUIApplication()" in text and '"--ui-testing"' not in text:
            return "%s launches Leaf without --ui-testing" % name
    return None if ruled else "found none of Leaf's sound, so this check is out of date"


def xcodebuild_command(spec, result_bundle, tests):
    command = ["xcodebuild", "test-without-building", "-project", "LeafReader.xcodeproj",
               "-scheme", "LeafReader", "-destination", "platform=iOS Simulator,id=" + spec["device_uuid"],
               "-derivedDataPath", spec["derived_data"], "-parallel-testing-enabled", "NO",
               "-resultBundlePath", str(result_bundle)]
    return command + ["-only-testing:" + identifier for identifier in tests]


def passed_cases(result_bundle):
    """Target/Class/method of every case that passed, from the result bundle itself."""
    found = set()
    def walk(nodes, target):
        for node in nodes:
            inside = node["name"] if str(node.get("nodeType", "")).endswith("test bundle") else target
            if node.get("nodeType") == "Test Case" and node.get("result") == "Passed":
                found.add("%s/%s" % (inside, node["nodeIdentifier"].removesuffix("()")))
            walk(node.get("children", []), inside)
    output = subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "tests",
                                      "--path", str(result_bundle)], text=True, timeout=60)
    walk(json.loads(output)["testNodes"], None)
    return found


def run_bounded(command, cwd, log, timeout):
    """The command's exit code, or None after a timeout. Never leaves it running, also on an interrupt."""
    with open(log, "w") as stream:
        process = subprocess.Popen(command, cwd=cwd, stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            return process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            return None
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=20)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait(timeout=10)


def prove_silent_voice(spec, metadata, evidence):
    """Run SILENCE_PROOF from the job's own build on its own device, or refuse the job."""
    worktree = Path(spec["worktree"])
    result = (worktree / spec["result_bundle"]).with_suffix(".silence.xcresult")
    log = (worktree / spec["log"]).with_suffix(".silence.log")
    if result.exists():
        raise RuntimeError("Silence proof already exists; refusing to overwrite evidence")
    proof = {"tests": SILENCE_PROOF, "result_bundle": str(result), "log": str(log), "started_at": stamp()}
    metadata["audio"]["silence_proof"] = proof
    atomic_json(evidence, metadata)
    proof["exit"] = run_bounded(xcodebuild_command(spec, result, SILENCE_PROOF), worktree, log, 300)
    try:
        proof["passed"] = sorted(passed_cases(result) & set(SILENCE_PROOF))
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        proof["passed"], proof["read_error"] = [], repr(error)
    proof["finished_at"] = stamp()
    atomic_json(evidence, metadata)
    if proof["exit"] != 0 or proof["passed"] != sorted(SILENCE_PROOF):
        raise AudioRefused("The build under test did not prove its voice silent (exit %s, %d of %d cases passed; see %s). "
                           "Not running; tell the coordinator."
                           % (proof["exit"], len(proof["passed"]), len(SILENCE_PROOF), log))


def silence_audio(spec, metadata, evidence):
    """Keep this job silent. Evidence `audio.silenced_by` says how:

    muted_output     the device is routed to a muted non-default output; returns the restore record
    leaf_test_volume no such output: Leaf plays at volume 0 in tests, proved on this build; returns None
    """
    holder = spec["lease_id"]
    target, outputs = acquire_silent_output(spec, holder)
    metadata["audio"] = {"host_outputs_before": outputs}
    if target is None:
        metadata["audio"].update(silenced=False, silenced_by=None)
        atomic_json(evidence, metadata)
        if job_has_audio_cases(spec):
            problem = silent_rule_problem(spec["worktree"])
            if problem:
                raise AudioRefused("No host output other than the Mac's default can be muted, and %s, so an audio "
                                   "case could be audible. Not running; tell the coordinator." % problem)
            prove_silent_voice(spec, metadata, evidence)
            metadata["audio"].update(silenced=True, silenced_by="leaf_test_volume")
            atomic_json(evidence, metadata)
        return None
    record = {"output": target["uid"], "output_name": target["name"], "holder": holder}
    metadata["audio"].update(record)
    try:
        record["device_state_before"] = boot_device(spec["device_uuid"])
        before = guest_route(spec["device_uuid"])
        record["route_before"] = before["output"]
        metadata["audio"].update(record)
        atomic_json(evidence, metadata)  # persist before the route changes
        after = set_guest_route(spec["device_uuid"], target["uid"])
        if after.get("output") != target["uid"]:
            raise RuntimeError("Guest audio route did not take: %r" % after)
        record["route_set"] = True
        metadata["audio"].update(record, silenced=True, silenced_by="muted_output")
        atomic_json(evidence, metadata)
        return record
    except BaseException:
        restore_audio(spec, record, metadata)
        raise


def restore_audio(spec, record, metadata, guard=None):
    """Put the guest route back (lease still ours), then leave the shared mute."""
    try:
        if record.get("route_set") or "route_before" in record:
            if guard is not None:
                subprocess.run(guard, check=True)
            route = set_guest_route(spec["device_uuid"], record.get("route_before") or SIM_DEFAULT_ROUTE)
            metadata["audio"]["route_after"] = route["output"]
            metadata["audio"]["route_restored"] = route["output"] == (record.get("route_before") or SIM_DEFAULT_ROUTE)
    finally:
        metadata["audio"]["mute_release"] = release_silent_output(spec["registry"], record["output"], record["holder"])
        metadata["audio"]["host_outputs_after"] = host_outputs()


class AudioWatch(threading.Thread):
    """Stop the job if its muted output becomes the Mac's default, is unmuted, or the route moves."""

    def __init__(self, spec, record, stop_job, interval=2.0):
        super().__init__(daemon=True)
        self.spec, self.record, self.stop_job, self.interval = spec, record, stop_job, interval
        self.finished = threading.Event()
        self.tripped = None
        self.failed_checks = 0

    def check(self):
        outputs = {output["uid"]: output for output in host_outputs()}
        output = outputs.get(self.record["output"])
        if output is None:
            return "the muted output disappeared"
        if output.get("default") or output.get("system_default"):
            set_host_mute(output["uid"], False)  # never leave the Mac's default output muted
            return "the muted output became the Mac's default; unmuted it"
        if not output.get("mute"):
            return "the output was unmuted"
        if guest_route(self.spec["device_uuid"]).get("output") != self.record["output"]:
            return "the simulator's audio route changed"
        return None

    def run(self):
        while not self.finished.wait(self.interval):
            try:
                problem = self.check()
                self.failed_checks = 0
            except Exception as error:
                # One failed probe can be a CoreSimulator hiccup; three in a row are not proof of silence.
                self.failed_checks += 1
                problem = "audio checks failed: %s" % error if self.failed_checks >= 3 else None
            if problem:
                self.tripped = problem
                self.stop_job()
                return


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("spec", type=Path)
    args = parser.parse_args()
    spec = json.loads(args.spec.read_text())
    worktree = Path(spec["worktree"])
    guard = [sys.executable, str(Path(__file__).resolve().with_name("simulator_lease.py")),
             "--registry", spec["registry"], "--slot", spec["slot"],
             "--owner", spec["owner"], "--lease", spec["lease_id"],
             "--head", spec["head"], "--device", spec["device_uuid"],
             "--worktree", str(worktree)]
    subprocess.run(guard + ["--require-idle"], check=True)
    result = worktree / spec["result_bundle"]
    if result.exists():
        raise RuntimeError("Result bundle already exists; refusing to overwrite evidence")
    metadata = {"spec": spec, "prepared_at": stamp()}
    evidence = worktree / spec["evidence"]
    env = os.environ.copy()
    for key, value in spec.get("test_runner_env", {}).items():
        env["TEST_RUNNER_" + key] = value
    command = xcodebuild_command(spec, spec["result_bundle"], spec["tests"])
    original = None
    original_clipboard = None
    process = None
    audio_record = None
    watch = None
    exit_code = 1
    def forward_signal(number, _frame):
        if process is None:
            raise KeyboardInterrupt
        if process.poll() is None:
            os.killpg(process.pid, number)
    previous_handlers = {number: signal.signal(number, forward_signal)
                         for number in (signal.SIGINT, signal.SIGTERM)}
    try:
        with preference_lock(spec["registry"]):
            original = keyboard_snapshot(spec["device_uuid"])
            metadata["original_keyboard"] = original
            atomic_json(evidence, metadata)  # persist before the first preference mutation
            set_keyboard(spec["device_uuid"], {"present": True, "value": False})
        subprocess.run(guard + ["--require-idle"], check=True)
        # Only the isolation experiment seeds/checks a clipboard token. Ordinary
        # UI suites may intentionally Copy and must not have their clipboard replaced.
        clipboard_token = clipboard_probe_token(spec)
        if clipboard_token is not None:
            original_clipboard = subprocess.check_output(
                ["xcrun", "simctl", "pbpaste", spec["device_uuid"]], timeout=10)
            subprocess.run(["xcrun", "simctl", "pbcopy", spec["device_uuid"]],
                           input=clipboard_token, timeout=10, check=True)
        audio_record = silence_audio(spec, metadata, evidence)
        started = time.monotonic()
        with open(worktree / spec["log"], "w") as log:
            process = subprocess.Popen(command, cwd=worktree, env=env, stdout=log,
                                       stderr=subprocess.STDOUT, start_new_session=True)
            metadata.update(started_at=stamp(), pid=process.pid, command=command)
            atomic_json(evidence, metadata)
            print(json.dumps({"event": "START", "slot": spec["slot"], "pid": process.pid,
                              "lease_id": spec["lease_id"]}), flush=True)
            if audio_record is not None:
                def stop_for_audio(job=process):
                    # Stop the app first: it can keep speaking after xcodebuild is gone.
                    subprocess.run(["xcrun", "simctl", "terminate", spec["device_uuid"], APP_BUNDLE],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
                    if job.poll() is None:
                        os.killpg(job.pid, signal.SIGTERM)
                watch = AudioWatch(spec, audio_record, stop_for_audio)
                watch.start()
            try:
                exit_code = process.wait(timeout=spec.get("timeout", 600))
            except subprocess.TimeoutExpired:
                metadata["timed_out"] = True
                for number, seconds in [(signal.SIGINT, 20), (signal.SIGTERM, 10), (signal.SIGKILL, 10)]:
                    os.killpg(process.pid, number)
                    try:
                        exit_code = process.wait(timeout=seconds)
                        break
                    except subprocess.TimeoutExpired:
                        continue
        if clipboard_token is not None:
            clipboard = subprocess.check_output(["xcrun", "simctl", "pbpaste", spec["device_uuid"]], timeout=10)
            metadata["clipboard_isolated"] = clipboard == clipboard_token
            if not metadata["clipboard_isolated"]:
                exit_code = exit_code or 1
        metadata.update(actual_exit=exit_code, finished_at=stamp(), seconds=time.monotonic() - started)
    except AudioRefused as refusal:
        metadata["audio"]["refused"] = str(refusal)
        print(json.dumps({"event": "AUDIO_REFUSED", "slot": spec["slot"], "lease_id": spec["lease_id"],
                          "reason": str(refusal)}), flush=True)
    finally:
        # An exception or interrupt must never restore preferences while our child still runs.
        if process is not None and process.poll() is None:
            os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=30)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait(timeout=10)
        if watch is not None:
            watch.finished.set()
            watch.join(timeout=60)
            if watch.tripped:
                metadata["audio"]["guard_tripped"] = watch.tripped
                exit_code = exit_code or 1
        if process is not None:
            metadata["actual_exit"] = process.returncode
            wait_for_runner_exit(spec["device_uuid"])
            metadata["runner_exit_verified"] = True
        if audio_record is not None:
            try:
                restore_audio(spec, audio_record, metadata, guard)
            except Exception as error:  # keep restoring the keyboard; report the failure
                metadata["audio"]["restore_error"] = repr(error)
                exit_code = exit_code or 1
        if original_clipboard is not None:
            subprocess.run(guard, check=True)
            subprocess.run(["xcrun", "simctl", "pbcopy", spec["device_uuid"]],
                           input=original_clipboard, timeout=10, check=True)
            metadata["clipboard_restored"] = True
        if original is not None:
            # Never restore preferences after ownership has moved to a different lease.
            subprocess.run(guard, check=True)
            with preference_lock(spec["registry"]):
                set_keyboard(spec["device_uuid"], original)
                metadata["restored_keyboard"] = keyboard_snapshot(spec["device_uuid"])
                metadata["preferences_restored"] = True
        atomic_json(evidence, metadata)
        for number, handler in previous_handlers.items():
            signal.signal(number, handler)
    print(json.dumps({"event": "RELEASE", "slot": spec["slot"], "actual_exit": exit_code,
                      "lease_id": spec["lease_id"], "evidence": str(evidence)}), flush=True)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
