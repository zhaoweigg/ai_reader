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
        self.assertTrue(job.job_has_audio_cases(case("SeriesManagementUITests")))  # whole class
        self.assertTrue(job.job_has_audio_cases({"tests": []}))
        self.assertFalse(job.job_has_audio_cases(case("SeriesManagementUITests/testPickerMove")))
        self.assertFalse(job.job_has_audio_cases(dict(case("ReaderUITests/testListenButton"), audio=False)))

    def test_audio_case_is_refused_when_only_the_default_output_can_be_muted(self):
        with tempfile.TemporaryDirectory() as directory:
            spec = dict(registry=directory + "/registry.json", slot="A", lease_id="L1", device_uuid="dev",
                        tests=["LeafReaderUITests/LeafReaderUITests/testNarrationContinuesInBackgroundInPages"])
            outputs, host = self.fake_host([self.AIRPODS, self.MONITOR])
            with host, patch.object(job, "set_guest_route") as route:
                with self.assertRaises(job.AudioRefused):
                    job.silence_audio(spec, {}, Path(directory) / "evidence.json")
                spec["tests"] = ["LeafReaderUITests/SeriesManagementUITests/testPickerMove"]
                metadata = {}
                self.assertIsNone(job.silence_audio(spec, metadata, Path(directory) / "evidence.json"))
                self.assertFalse(metadata["audio"]["silenced"])
                route.assert_not_called()
            self.assertFalse(outputs[0]["mute"])  # the default was never muted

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
