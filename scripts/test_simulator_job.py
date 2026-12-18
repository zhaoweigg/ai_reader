import copy
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

module_spec = importlib.util.spec_from_file_location("simulator_job", Path(__file__).with_name("simulator_job.py"))
job = importlib.util.module_from_spec(module_spec)
module_spec.loader.exec_module(job)


class SimulatorJobTests(unittest.TestCase):
    def test_stale_lease_aborts_before_any_device_or_preference_access(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "spec.json"
            path.write_text(json.dumps(dict(worktree=directory, registry=directory + "/registry.json",
                slot="A", owner="worker", lease_id="stale", head="head", device_uuid="device")))
            with patch.object(sys, "argv", ["simulator_job.py", str(path)]), \
                 patch.object(job.subprocess, "run", side_effect=subprocess.CalledProcessError(2, "guard")) as run, \
                 patch.object(job, "device_preferences") as preferences:
                with self.assertRaises(subprocess.CalledProcessError):
                    job.main()
                preferences.assert_not_called()
                self.assertEqual(run.call_count, 1)
                self.assertIn("--require-idle", run.call_args.args[0])
                self.assertEqual(Path(run.call_args.args[0][1]), Path(job.__file__).resolve().with_name("simulator_lease.py"))

    def test_stale_lease_cannot_use_an_obsolete_permissive_worktree_guard(self):
        # An older feature branch may have a different CLI or guard. Never copy
        # into its frozen tracked tree or let its old guard bypass current leases.
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q", directory], check=True)
            (root / "scripts").mkdir()
            (root / "scripts/simulator_lease.py").write_text("raise SystemExit(0)\n")
            subprocess.run(["git", "add", "."], cwd=root, check=True)
            subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                            "commit", "-qm", "old branch guard"], cwd=root, check=True)
            head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
            registry = root / "registry.json"
            registry.write_text(json.dumps({"slots": {"C": {"owner_thread": "new-owner",
                "lease_id": "new-lease", "head": head, "device_uuid": "C-device", "state": "assigned"}}}))
            spec = root / "spec.json"
            spec.write_text(json.dumps(dict(worktree=directory, registry=str(registry), slot="C",
                owner="stale-owner", lease_id="stale-lease", head=head, device_uuid="C-device")))
            with patch.object(sys, "argv", ["simulator_job.py", str(spec)]), \
                 patch.object(job, "keyboard_snapshot") as preferences:
                with self.assertRaises(subprocess.CalledProcessError):
                    job.main()
                preferences.assert_not_called()
            self.assertEqual((root / "scripts/simulator_lease.py").read_text(), "raise SystemExit(0)\n")
            self.assertEqual(subprocess.check_output(["git", "diff", "--name-only"], cwd=root, text=True), "")

    def test_absent_keyboard_restoration_preserves_own_other_keys_and_peer_device(self):
        values = {"A": {"Scale": 0.75}, "B": {"ConnectHardwareKeyboard": True, "Scale": 1.0}}
        peer = copy.deepcopy(values["B"])
        with patch.object(job, "device_preferences", side_effect=lambda device: values[device].copy()), \
             patch.object(job, "write_device_preferences", side_effect=lambda device, value: values.__setitem__(device, value)):
            original = job.keyboard_snapshot("A")
            job.set_keyboard("A", {"present": True, "value": False})
            values["A"]["Window"] = "retained"
            job.set_keyboard("A", original)
        self.assertEqual(values["A"], {"Scale": 0.75, "Window": "retained"})
        self.assertEqual(values["B"], peer)

    def test_clipboard_probe_is_opt_in_so_copy_suites_can_change_it(self):
        self.assertIsNone(job.clipboard_probe_token({}))
        spec = {"slot": "A", "test_runner_env": {"LEAF_ISOLATION_RUN": "unique-run"}}
        self.assertIsNone(job.clipboard_probe_token(spec))
        spec["clipboard_probe"] = True
        self.assertEqual(job.clipboard_probe_token(spec), b"A-unique-run")

    def test_runner_exit_wait_is_scoped_to_the_assigned_uuid(self):
        peer = "42 /Devices/B/data/LeafReaderUITests-Runner.app/LeafReaderUITests-Runner"
        own = "43 /Devices/A/data/LeafReaderUITests-Runner.app/LeafReaderUITests-Runner"
        with patch.object(job.subprocess, "check_output", return_value=peer):
            job.wait_for_runner_exit("A", timeout=0)
        with patch.object(job.subprocess, "check_output", return_value=own):
            with self.assertRaisesRegex(RuntimeError, "retain the lease"):
                job.wait_for_runner_exit("A", timeout=0)

    def test_boolean_and_integer_preference_types_restore_exactly(self):
        for original_value in (False, True, 0, 1):
            value = {"ConnectHardwareKeyboard": original_value}
            def write(_device, updated):
                value.clear(); value.update(updated)
            with patch.object(job, "device_preferences", side_effect=lambda _: value.copy()), \
                 patch.object(job, "write_device_preferences", side_effect=write):
                original = job.keyboard_snapshot("A")
                job.set_keyboard("A", {"present": True, "value": False})
                job.set_keyboard("A", original)
            self.assertIs(type(value["ConnectHardwareKeyboard"]), type(original_value))
            self.assertEqual(value["ConnectHardwareKeyboard"], original_value)

    # Silent audio --------------------------------------------------------

    AIRPODS = {"uid": "airpods", "name": "AirPods", "default": True, "system_default": True,
               "mute": False, "mute_settable": True, "transport": "blue"}
    SPEAKERS = {"uid": "speakers", "name": "Speakers", "default": False, "system_default": False,
                "mute": False, "mute_settable": True, "transport": "bltn"}
    MONITOR = {"uid": "monitor", "name": "Monitor", "default": False, "system_default": False,
               "mute": None, "mute_settable": False, "transport": "dprt"}

    def fake_host(self, outputs):
        """host_outputs/set_host_mute against an in-memory list of outputs."""
        outputs = [dict(output) for output in outputs]
        def set_mute(uid, mute):
            next(output for output in outputs if output["uid"] == uid)["mute"] = mute
        return outputs, patch.multiple(job, host_outputs=lambda: [dict(output) for output in outputs],
                                       set_host_mute=set_mute)

    def test_silent_output_is_never_the_macs_default_or_alert_output(self):
        alert = dict(self.SPEAKERS, system_default=True)
        self.assertIsNone(job.choose_silent_output([self.AIRPODS, alert, self.MONITOR]))
        self.assertEqual(job.choose_silent_output([self.AIRPODS, self.MONITOR, self.SPEAKERS])["uid"], "speakers")
        # Speakers as the default (headphones gone): nothing else can be muted.
        self.assertIsNone(job.choose_silent_output([dict(self.SPEAKERS, default=True), self.MONITOR]))

    def test_audio_cases_are_recognised_by_name_or_by_running_a_whole_class(self):
        case = lambda name: {"tests": ["LeafReaderUITests/" + name]}
        self.assertTrue(job.job_has_audio_cases(case("LeafReaderUITests/testNarrationContinuesInBackgroundInPages")))
        self.assertTrue(job.job_has_audio_cases(case("TodaysPortionListenUITests/testPauseStops")))
        for speaks in ("testMarkSpokenSentenceInPages", "testReaderControlFramesInPDF", "testAskLeafTheFloatingButtonAndThePlayerKeepClearOfTheLineInPages"):
            self.assertTrue(job.job_has_audio_cases(case("LeafReaderUITests/" + speaks)), speaks)
        self.assertTrue(job.job_has_audio_cases(case("SeriesManagementUITests")))  # whole class
        self.assertTrue(job.job_has_audio_cases({"tests": []}))
        self.assertFalse(job.job_has_audio_cases(case("SeriesManagementUITests/testPickerMove")))
        self.assertFalse(job.job_has_audio_cases(dict(case("ReaderUITests/testListenButton"), audio=False)))

    NARRATION = ["LeafReaderUITests/LeafReaderUITests/testNarrationContinuesInBackgroundInPages"]
    RULED = {
        job.SILENCE_RULE: "enum SilentTestAudio { static func apply(to utterance: AVSpeechUtterance) {} }",
        "LeafReader/Speech.swift": "let u = AVSpeechUtterance(string: text)\nSilentTestAudio.apply(to: u)\n",
        "LeafReader/Notes.swift": "let p = try AVAudioPlayer(contentsOf: url)\nSilentTestAudio.apply(to: p)\n",
        "LeafReaderTests/Tests.swift": "try speaker.speak(text); synthesizer.write(utterance) { _ in }\n",
        "LeafReaderUITests/UITests.swift": 'let app = XCUIApplication(); app.launchArguments = ["--ui-testing"]\n'}

    def source(self, directory, **changes):
        """A git checkout whose Swift files follow the silent rule, apart from `changes`."""
        files = dict(self.RULED, **changes)
        subprocess.run(["git", "init", "-q", directory], check=True)
        for name, text in files.items():
            if text is None:
                continue
            path = Path(directory) / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        subprocess.run(["git", "add", "."], cwd=directory, check=True)

    def job_spec(self, directory, tests=None):
        return dict(registry=directory + "/registry.json", slot="A", lease_id="L1", device_uuid="dev",
                    worktree=directory, derived_data="dd", result_bundle="R.xcresult", log="R.log",
                    tests=tests or self.NARRATION)

    def test_source_rule_fails_closed_for_old_heads_and_for_any_sound_outside_the_rule(self):
        speech = "let u = AVSpeechUtterance(string: text)\n"
        for changes, reason in [
                ({}, None),
                ({job.SILENCE_RULE: None}, "no silent test rule"),
                ({"LeafReader/Speech.swift": speech}, "Speech.swift makes sound without"),
                ({"LeafReader/Speech.swift": speech + "// SilentTestAudio.apply(to: u)\n"}, "Speech.swift makes sound without"),
                ({"LeafReader/Speech.swift": speech * 2 + "SilentTestAudio.apply(to: u)\n"}, "Speech.swift makes sound without"),
                ({"LeafReader/Preview.swift": "AVPlayer(url: sample).play()"}, "does not cover"),
                ({"LeafReaderTests/Tests.swift": "synthesizer.speak(utterance)"}, "plays sound itself"),
                ({"LeafReaderUITests/UITests.swift": "XCUIApplication().launch()"}, "without --ui-testing"),
                ({"LeafReader/Speech.swift": "", "LeafReader/Notes.swift": ""}, "out of date")]:
            with self.subTest(reason=reason), tempfile.TemporaryDirectory() as directory:
                self.source(directory, **changes)
                problem = job.silent_rule_problem(directory)
                if reason is None:
                    self.assertIsNone(problem)
                else:
                    self.assertIn(reason, problem)

    def test_this_checkout_keeps_the_silent_rule(self):
        self.assertIsNone(job.silent_rule_problem(Path(job.__file__).resolve().parent.parent))

    def test_audio_case_on_an_old_head_is_refused_when_only_the_default_output_can_be_muted(self):
        with tempfile.TemporaryDirectory() as directory:
            self.source(directory, **{job.SILENCE_RULE: None})
            evidence = Path(directory) / "evidence.json"
            for outputs in ([self.AIRPODS, self.MONITOR], [dict(self.SPEAKERS, default=True, system_default=True)]):
                outputs, host = self.fake_host(outputs)
                with host, patch.object(job, "set_guest_route") as route, \
                     patch.object(job, "run_bounded", side_effect=AssertionError("nothing may start")):
                    metadata = {}
                    with self.assertRaisesRegex(job.AudioRefused, "no silent test rule"):
                        job.silence_audio(self.job_spec(directory), metadata, evidence)
                    self.assertFalse(metadata["audio"]["silenced"])
                    quiet = self.job_spec(directory, ["LeafReaderUITests/SeriesManagementUITests/testPickerMove"])
                    metadata = {}
                    self.assertIsNone(job.silence_audio(quiet, metadata, evidence))
                    self.assertFalse(metadata["audio"]["silenced"])
                    self.assertIsNone(metadata["audio"]["silenced_by"])
                    route.assert_not_called()
                self.assertFalse(outputs[0]["mute"])  # the default was never muted

    def run_with_proof(self, directory, exit_code, passed):
        """silence_audio with the Speakers as the default and a fake proof run."""
        outputs, host = self.fake_host([dict(self.SPEAKERS, default=True, system_default=True), self.MONITOR])
        metadata = {}
        with host, patch.object(job, "set_guest_route") as route, patch.object(job, "boot_device") as boot, \
             patch.object(job, "set_host_mute") as mute, patch.object(job, "passed_cases", return_value=set(passed)), \
             patch.object(job, "run_bounded", return_value=exit_code) as launched:
            try:
                self.assertIsNone(job.silence_audio(self.job_spec(directory), metadata, Path(directory) / "evidence.json"))
            finally:
                for untouched in (route, boot, mute):
                    untouched.assert_not_called()
        return metadata["audio"], launched.call_args.args[0]

    def test_without_a_mutable_output_an_audio_case_runs_once_its_build_proves_silence(self):
        with tempfile.TemporaryDirectory() as directory:
            self.source(directory)
            audio, command = self.run_with_proof(directory, 0, job.SILENCE_PROOF)
        self.assertTrue(audio["silenced"])
        self.assertEqual(audio["silenced_by"], "leaf_test_volume")
        self.assertEqual(audio["silence_proof"]["passed"], sorted(job.SILENCE_PROOF))
        self.assertIn("platform=iOS Simulator,id=dev", command)
        self.assertEqual(command[command.index("-derivedDataPath") + 1], "dd")  # the build under test
        self.assertEqual([part for part in command if part.startswith("-only-testing:")],
                         ["-only-testing:" + name for name in job.SILENCE_PROOF])

    def test_a_failed_skipped_or_missing_proof_refuses_the_job(self):
        for exit_code, passed in [(65, job.SILENCE_PROOF[1:]), (None, job.SILENCE_PROOF), (0, job.SILENCE_PROOF[1:]), (0, []), (1, job.SILENCE_PROOF)]:
            with self.subTest(exit=exit_code, passed=len(passed)), tempfile.TemporaryDirectory() as directory:
                self.source(directory)
                with self.assertRaisesRegex(job.AudioRefused, "did not prove"):
                    self.run_with_proof(directory, exit_code, passed)
                saved = json.loads((Path(directory) / "evidence.json").read_text())
                self.assertFalse(saved["audio"]["silenced"])

    def test_a_hanging_proof_is_ended(self):
        with tempfile.TemporaryDirectory() as directory:
            started = job.time.monotonic()
            self.assertIsNone(job.run_bounded(["sleep", "30"], directory, Path(directory) / "log", 0.2))
            self.assertLess(job.time.monotonic() - started, 10)
            self.assertEqual(job.run_bounded(["false"], directory, Path(directory) / "log", 5), 1)

    def test_passed_cases_reads_targets_and_ignores_skips_and_failures(self):
        case = lambda name, result: {"nodeType": "Test Case", "name": name, "nodeIdentifier": "Suite/" + name, "result": result}
        tree = {"testNodes": [{"nodeType": "Test Plan", "name": "LeafReader", "children": [
            {"nodeType": "Unit test bundle", "name": "LeafReaderTests", "children": [
                {"nodeType": "Test Suite", "name": "Suite", "children": [
                    case("testA()", "Passed"), case("testB()", "Skipped"), case("testC()", "Failed")]}]}]}]}
        with patch.object(job.subprocess, "check_output", return_value=json.dumps(tree)):
            self.assertEqual(job.passed_cases("R.xcresult"), {"LeafReaderTests/Suite/testA"})

    def test_restoring_a_mute_never_mutes_an_output_that_became_the_default(self):
        state = {"outputs": {"speakers": {"name": "Speakers", "original_mute": True, "holders": {}}}}
        outputs, host = self.fake_host([dict(self.SPEAKERS, default=True)])
        with host:
            job.prune_holders(state, job.host_outputs())
        self.assertFalse(outputs[0]["mute"])
        self.assertEqual(state["outputs"], {})

    def test_job_routes_its_device_to_the_muted_output_and_restores_both(self):
        with tempfile.TemporaryDirectory() as directory:
            spec = dict(registry=directory + "/registry.json", slot="A", lease_id="L1", device_uuid="dev",
                        tests=["LeafReaderUITests/LeafReaderUITests/testNarrationContinuesInBackgroundInPages"])
            outputs, host = self.fake_host([self.AIRPODS, self.SPEAKERS])
            routes = {"dev": job.SIM_DEFAULT_ROUTE}
            def set_route(device, uid):
                routes[device] = uid or job.SIM_DEFAULT_ROUTE
                return {"output": routes[device]}
            with host, patch.object(job, "boot_device", return_value="Booted"), \
                 patch.object(job, "guest_route", side_effect=lambda device: {"output": routes[device]}), \
                 patch.object(job, "set_guest_route", side_effect=set_route):
                metadata = {}
                record = job.silence_audio(spec, metadata, Path(directory) / "evidence.json")
                self.assertEqual(routes["dev"], "speakers")
                self.assertEqual([output["mute"] for output in outputs], [False, True])
                job.restore_audio(spec, record, metadata)
            self.assertEqual(routes["dev"], job.SIM_DEFAULT_ROUTE)
            self.assertEqual([output["mute"] for output in outputs], [False, False])
            self.assertTrue(metadata["audio"]["route_restored"])
            self.assertEqual(metadata["audio"]["silenced_by"], "muted_output")
            self.assertEqual(metadata["audio"]["mute_release"], "restored")

    def test_shared_mute_is_restored_by_the_last_holder_only(self):
        with tempfile.TemporaryDirectory() as directory:
            registry = directory + "/registry.json"
            outputs, host = self.fake_host([self.AIRPODS, self.SPEAKERS])
            with host:
                spec = lambda slot, lease: dict(registry=registry, slot=slot, lease_id=lease, device_uuid=slot)
                first, _ = job.acquire_silent_output(spec("A", "LA"), "LA")
                second, _ = job.acquire_silent_output(spec("B", "LB"), "LB")
                self.assertEqual(first["uid"], second["uid"])
                self.assertEqual(job.release_silent_output(registry, "speakers", "LA"), "still held by LB")
                self.assertTrue(outputs[1]["mute"])
                self.assertEqual(job.release_silent_output(registry, "speakers", "LB"), "restored")
                self.assertFalse(outputs[1]["mute"])

    def test_a_dead_holder_cannot_keep_or_lose_the_original_mute(self):
        with tempfile.TemporaryDirectory() as directory:
            registry = directory + "/registry.json"
            dead = subprocess.Popen(["true"]); dead.wait()
            (Path(directory) / "simulator-audio.json").write_text(json.dumps({"outputs": {"speakers": {
                "name": "Speakers", "original_mute": False, "holders": {"old": {"pid": dead.pid}}}}}))
            outputs, host = self.fake_host([self.AIRPODS, dict(self.SPEAKERS, mute=True)])
            with host:
                job.acquire_silent_output(dict(registry=registry, slot="A", lease_id="new", device_uuid="A"), "new")
                state = json.loads((Path(directory) / "simulator-audio.json").read_text())
                self.assertEqual(list(state["outputs"]["speakers"]["holders"]), ["new"])
                self.assertFalse(state["outputs"]["speakers"]["original_mute"])
                self.assertEqual(job.release_silent_output(registry, "speakers", "new"), "restored")
            self.assertFalse(outputs[1]["mute"])

    def test_watch_stops_the_job_and_unmutes_an_output_that_became_the_default(self):
        outputs, host = self.fake_host([dict(self.AIRPODS, default=False, system_default=False),
                                        dict(self.SPEAKERS, mute=True)])
        stopped = []
        with host, patch.object(job, "guest_route", return_value={"output": "speakers"}):
            watch = job.AudioWatch({"device_uuid": "dev"}, {"output": "speakers"}, lambda: stopped.append(1))
            self.assertIsNone(watch.check())
            outputs[1]["default"] = True  # the headphones went away
            self.assertIn("default", watch.check())
        self.assertFalse(outputs[1]["mute"])

    def test_watch_stops_the_job_when_the_route_moves(self):
        outputs, host = self.fake_host([self.AIRPODS, dict(self.SPEAKERS, mute=True)])
        with host, patch.object(job, "guest_route", return_value={"output": job.SIM_DEFAULT_ROUTE}):
            problem = job.AudioWatch({"device_uuid": "dev"}, {"output": "speakers"}, lambda: None).check()
        self.assertIn("route", problem)


if __name__ == "__main__":
    unittest.main()
