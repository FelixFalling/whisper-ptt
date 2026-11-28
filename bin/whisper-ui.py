#!/usr/bin/env python3
"""Desktop controls for dictation and its local cleanup model."""
import fcntl
import json
import os
import time
from pathlib import Path
import subprocess
import sys
import urllib.error
import urllib.request

HOME=Path.home()
UNIT='whisper-ptt.service'
STATE=HOME/'.local/state/whisper-ptt/polish'
CLI=HOME/'.local/bin/whisper-ptt'
CONFIG=HOME/'.config/whisper-ptt/config.json'
def active():
    return subprocess.run(['systemctl','--user','is-active','--quiet',UNIT],timeout=10).returncode==0
def unload():
    cfg=json.loads(CONFIG.read_text())
    req=urllib.request.Request(cfg.get('ollama_url','http://127.0.0.1:11434').rstrip('/')+'/api/generate',
        data=json.dumps({'model':cfg.get('polish_model','qwen3:14b'),'keep_alive':0}).encode(),
        headers={'Content-Type':'application/json'})
    try:
        with urllib.request.urlopen(req,timeout=20) as response:
            response.read()
    except urllib.error.URLError as exc:
        raise RuntimeError('Dictation setting changed, but cleanup model could not be unloaded: '+str(exc)) from exc

STATUS=Path(os.environ.get('XDG_RUNTIME_DIR') or '/tmp')/'whisper-ptt'/'status.json'

def wait_until_idle(limit=60,poll=0.3):
    """Lets a dictation in progress finish (recorded, transcribed and typed) before Whisper is
    stopped. Stopping used to throw it away: switched off from the Mac while someone was
    talking here, the words were lost. After `limit` seconds it stops anyway."""
    deadline=time.monotonic()+limit
    while time.monotonic()<deadline and active():
        try:
            state=json.loads(STATUS.read_text()).get('state')
        except (OSError,ValueError):
            return
        if state not in ('recording','working'):
            return
        time.sleep(poll)

def polish_preference():
    """The Cleanup switch's position: its own file, or before it was ever flipped, config.json."""
    if STATE.exists():
        return STATE.read_text().strip()=='on'
    try:
        return bool(json.loads(CONFIG.read_text()).get('polish',True))
    except (OSError,ValueError):
        return True

def one_at_a_time():
    """The lock bin/whisper-ptt takes for the pedal: the Mac's switch, the GNOME buttons and a
    pedal press used to be able to start and stop Whisper over each other. Commands run from
    here are told the lock is held (WHISPER_PTT_LOCKED), or they would wait for it."""
    folder=os.environ.get('XDG_RUNTIME_DIR') or '/tmp'
    lock=open(os.path.join(folder,'whisper-ptt-switch.lock'),'a')
    if not os.environ.get('WHISPER_PTT_LOCKED'):
        fcntl.flock(lock,fcntl.LOCK_EX)
    os.environ['WHISPER_PTT_LOCKED']='1'
    return lock

def main():
    args=sys.argv[1:]
    held=one_at_a_time() if args and args[0] in ('all','dictation','polish') else None
    if args==['status']:
        print(json.dumps({'active':active(),'polish':polish_preference()}))
    elif args in (['all','on'],['all','off']):
        # Whisper on or off, as the GNOME button and the Mac's remote switch do. The Cleanup
        # setting is left as it is: switching it to match made Cleanup come back on with
        # Whisper even when it had been off, and the right pedal (`whisper-ptt toggle`) left
        # it alone, so the same on/off ended differently depending on how it was done.
        on=args[1]=='on'
        if not on:
            wait_until_idle()
            # Stop first: a trigger key must no longer start recordings during unload.
            subprocess.run(['systemctl','--user','stop',UNIT],check=True,timeout=60)
            unload()
        else:
            subprocess.run(['systemctl','--user','start',UNIT],check=True,timeout=60)
            if polish_preference():     # load the cleanup model now, as the switch does
                subprocess.run([str(CLI),'polish','on','--quiet'],check=True,timeout=10)
    elif args in (['dictation','on'],['dictation','off']):
        on=args[1]=='on'
        if not on: wait_until_idle()
        subprocess.run(['systemctl','--user','start' if on else 'stop',UNIT],check=True,timeout=60)
        if not on: unload()
    elif args in (['polish','on'],['polish','off']):
        on=args[1]=='on'
        # Persist the preference without warming a model while dictation is stopped.
        STATE.parent.mkdir(parents=True,exist_ok=True)
        STATE.write_text(args[1]+'\n')
        if on and active():
            subprocess.run([str(CLI),'polish','on','--quiet'],check=True,timeout=10)
        elif not on: unload()
    elif args==['wait-idle']:
        wait_until_idle()
    else:
        raise SystemExit('Usage: whisper-ui.py status | all on|off | dictation on|off | polish on|off | wait-idle')
if __name__=='__main__':
    try: main()
    except Exception as exc:
        print(str(exc),file=sys.stderr)
        sys.exit(1)
