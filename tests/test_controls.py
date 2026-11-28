try:  # first: the tests' temporary files go in one folder (tests/scratch.py)
    import scratch  # noqa: F401
except ModuleNotFoundError:  # run as tests.<module> from the repository
    from tests import scratch  # noqa: F401
import importlib.util
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch,Mock
spec=importlib.util.spec_from_file_location('controls',Path(__file__).resolve().parent.parent/'bin/whisper-ui.py')
c=importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)
class Controls(unittest.TestCase):
    def setUp(self):
        # These tests switch nothing real; the idle wait would read the real status file.
        self.idle=patch.object(c,'wait_until_idle')
        self.idle.start()
    def tearDown(self):
        self.idle.stop()
    def test_off_stops_service_before_unload(self):
        events=[]
        with patch.object(c.sys,'argv',['ui','dictation','off']),patch.object(c.subprocess,'run',side_effect=lambda *a,**k:events.append(a[0])),patch.object(c,'unload',side_effect=lambda:events.append('unload')):
            c.main()
        self.assertEqual(events,[['systemctl','--user','stop',c.UNIT],'unload'])
    def test_stop_failure_does_not_unload(self):
        with patch.object(c.sys,'argv',['ui','dictation','off']),patch.object(c.subprocess,'run',side_effect=RuntimeError('failed')),patch.object(c,'unload') as unload:
            with self.assertRaises(RuntimeError): c.main()
            unload.assert_not_called()
    def test_cleanup_off_unloads_and_preserves_service(self):
        with TemporaryDirectory() as folder,patch.object(c,'STATE',Path(folder)/'polish'),patch.object(c.sys,'argv',['ui','polish','off']),patch.object(c.subprocess,'run') as run,patch.object(c,'unload') as unload:
            c.main()
            self.assertEqual(c.STATE.read_text(),'off\n')
            unload.assert_called_once()
            run.assert_not_called()
    def test_cleanup_on_while_stopped_does_not_warm(self):
        with TemporaryDirectory() as folder,patch.object(c,'STATE',Path(folder)/'polish'),patch.object(c.sys,'argv',['ui','polish','on']),patch.object(c,'active',return_value=False),patch.object(c.subprocess,'run') as run:
            c.main()
            self.assertEqual(c.STATE.read_text(),'on\n')
            run.assert_not_called()
    # BUG: the GNOME button and the Mac's switch set Cleanup to match Whisper, so it came
    # back on with Whisper even when it had been off; the pedal left it alone.
    def test_master_off_stops_and_unloads_and_keeps_the_cleanup_setting(self):
        for setting in ('on\n','off\n'):
            events=[]
            with TemporaryDirectory() as folder,patch.object(c,'STATE',Path(folder)/'polish'),patch.object(c.sys,'argv',['ui','all','off']),patch.object(c.subprocess,'run',side_effect=lambda *a,**k:events.append(a[0])),patch.object(c,'unload',side_effect=lambda:events.append('unload')):
                c.STATE.write_text(setting)
                c.main()
                self.assertEqual(events,[['systemctl','--user','stop',c.UNIT],'unload'])
                self.assertEqual(c.STATE.read_text(),setting)
    def test_master_on_starts_and_warms_only_when_cleanup_is_on(self):
        for setting,expected in (('on\n',[['systemctl','--user','start',c.UNIT],[str(c.CLI),'polish','on','--quiet']]),
                                 ('off\n',[['systemctl','--user','start',c.UNIT]])):
            events=[]
            with TemporaryDirectory() as folder,patch.object(c,'STATE',Path(folder)/'polish'),patch.object(c.sys,'argv',['ui','all','on']),patch.object(c.subprocess,'run',side_effect=lambda *a,**k:events.append(a[0])),patch.object(c,'unload') as unload:
                c.STATE.write_text(setting)
                c.main()
                self.assertEqual(events,expected)
                self.assertEqual(c.STATE.read_text(),setting)
                unload.assert_not_called()
    def test_master_off_service_failure_preserves_preference(self):
        with TemporaryDirectory() as folder,patch.object(c,'STATE',Path(folder)/'polish'),patch.object(c.sys,'argv',['ui','all','off']),patch.object(c.subprocess,'run',side_effect=RuntimeError('stop failed')),patch.object(c,'unload') as unload:
            c.STATE.write_text('on\n')
            with self.assertRaises(RuntimeError): c.main()
            self.assertEqual(c.STATE.read_text(),'on\n')
            unload.assert_not_called()
class WaitsForTheDictation(unittest.TestCase):
    # BUG: switched off from the Mac while someone was talking here, the dictation was lost.
    def test_off_waits_while_a_dictation_is_recorded_or_typed(self):
        import json,tempfile
        status=Path(tempfile.mkdtemp())/'status.json'
        states=iter(['recording','recording','working','idle'])
        def read(_self=None):
            status.write_text(json.dumps({'state':next(states)}))
            return status.read_text()
        with patch.object(c,'STATUS',status),patch.object(c,'active',return_value=True),patch.object(c.time,'sleep') as sleep,patch.object(type(status),'read_text',lambda p:json.dumps({'state':next(states)})):
            c.wait_until_idle(limit=60)
        self.assertEqual(sleep.call_count,3)
    def test_it_gives_up_after_the_limit_and_when_whisper_is_already_off(self):
        import json,tempfile
        status=Path(tempfile.mkdtemp())/'status.json'
        status.write_text(json.dumps({'state':'recording'}))
        with patch.object(c,'STATUS',status),patch.object(c,'active',return_value=True):
            started=c.time.monotonic(); c.wait_until_idle(limit=0.3,poll=0.05)
            self.assertLess(c.time.monotonic()-started,2)
        with patch.object(c,'STATUS',status),patch.object(c,'active',return_value=False),patch.object(c.time,'sleep') as sleep:
            c.wait_until_idle(limit=60)
            sleep.assert_not_called()
if __name__=='__main__': unittest.main()
