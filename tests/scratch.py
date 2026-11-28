"""Every temporary file and folder the tests make goes in one folder, removed when the run
ends. Each test module imports this first: the tests used to leave hundreds of folders and
recordings behind in /tmp. TMPDIR is set too, for the commands the tests run."""
import atexit
import os
import shutil
import tempfile

if not os.environ.get("WHISPER_PTT_TEST_TMP"):
    folder = tempfile.mkdtemp(prefix="whisper-ptt-tests-")
    os.environ["WHISPER_PTT_TEST_TMP"] = os.environ["TMPDIR"] = folder
    tempfile.tempdir = folder
    atexit.register(shutil.rmtree, folder, True)
