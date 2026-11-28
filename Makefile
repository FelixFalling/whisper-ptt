.DEFAULT_GOAL := help
SHELL := /bin/bash
ROOT := $(realpath $(dir $(lastword $(MAKEFILE_LIST))))
PYTHON ?= python3
VENV_PYTHON ?= $(ROOT)/venv/bin/python
UNIT := whisper-ptt.service

.PHONY: help check check-settings check-indicator test test-full deploy status logs start stop push publish update require-clean mac-app mac-install mac-test
help: ## List available commands
	@awk 'BEGIN {FS = ":.*## "} /^[a-z-]+:.*## / {printf "  make %-12s %s\n", $$1, $$2}' "$(ROOT)/Makefile"

check: ## Check Python, shell, JSON, and GNOME JavaScript syntax
	@cd "$(ROOT)" && $(PYTHON) tools/check.py
	@cd "$(ROOT)" && bash -n bin/whisper-ptt bin/whisper-history install-links.sh tools/check-indicator.sh mac/install.sh mac/package.sh mac/app/build.sh mac/app/signing.sh mac/app/remote-build.sh tools/deploy.sh tools/shell-rig.sh mac/app/Tests/run.sh bin/whisper-settings tests/settings_snapshot.sh
	@cd "$(ROOT)" && node --input-type=module --check < gnome-extension/whisper-polish@felixfalling/extension.js
	@cd "$(ROOT)" && node --input-type=module --check < bin/whisper-history.js
	@cd "$(ROOT)" && node --input-type=module --check < bin/whisper-settings.js
	@cd "$(ROOT)" && node --input-type=module --check < bin/whisper-settings-ui.js

test: check ## Run fast control tests with mocked systemd and Ollama
	@cd "$(ROOT)" && $(PYTHON) -m unittest discover -s tests -p test_controls.py -v
	@cd "$(ROOT)" && $(PYTHON) -m unittest discover -s tests -p test_remote_switch.py -v
	@cd "$(ROOT)" && $(PYTHON) -m unittest discover -s tests -p test_short_entries.py -v
	@cd "$(ROOT)" && $(PYTHON) -m unittest discover -s tests -p test_logging.py -v
	@cd "$(ROOT)" && $(PYTHON) -m unittest discover -s tests -p test_cli.py -v

test-full: test ## Run the complete daemon suite using the virtual environment
	@cd "$(ROOT)" && "$(VENV_PYTHON)" -m unittest discover -s tests -v

check-settings: ## Draw the settings window on a hidden display and work its rows (a throwaway settings file)
	@bash "$(ROOT)/tests/settings_snapshot.sh" "$(ROOT)/build/settings"

check-indicator: ## Draw every state of the GNOME button in a throwaway shell and check its rules
	@bash "$(ROOT)/tools/check-indicator.sh"

deploy: test ## Check and test, refresh links, then restart the local service
	@cd "$(ROOT)" && bash tools/deploy.sh

status: ## Show service state and recent startup output
	@systemctl --user status $(UNIT) --no-pager

logs: ## Show readable input/output blocks (can contain dictated text)
	@bash "$(ROOT)/bin/whisper-ptt" logs

start: ## Enable Whisper and cleanup now, without changing login preferences
	@$(PYTHON) "$(ROOT)/bin/whisper-ui.py" all on

stop: ## Stop Whisper and cleanup and request cleanup-model unloading
	@$(PYTHON) "$(ROOT)/bin/whisper-ui.py" all off

require-clean:
	@cd "$(ROOT)" && test -z "$$(git status --porcelain)" || { echo 'Commit or stash local changes before publishing or updating.' >&2; exit 1; }

push: test ## Check and test, then push existing commits to GitHub
	@$(MAKE) --no-print-directory -C "$(ROOT)" require-clean
	@cd "$(ROOT)" && git push -u origin HEAD

publish: ## Deploy locally, then push existing commits
	@$(MAKE) --no-print-directory -C "$(ROOT)" require-clean
	@$(MAKE) --no-print-directory -C "$(ROOT)" deploy
	@$(MAKE) --no-print-directory -C "$(ROOT)" push

update: ## Pull committed updates from GitHub and deploy locally
	@cd "$(ROOT)" && test -z "$$(git status --porcelain)" || { echo 'Commit or stash local changes before make update.' >&2; exit 1; }
	@cd "$(ROOT)" && git pull --ff-only
	@$(MAKE) --no-print-directory -C "$(ROOT)" deploy

mac-app: ## Build the Mac menu bar app over SSH; the .dmg lands in the Mac's Downloads (MAC=ssh-host)
	@test -n "$(MAC)" || { echo 'Name the Mac: make mac-app MAC=<ssh host>' >&2; exit 1; }
	@bash "$(ROOT)/mac/app/remote-build.sh" "$(MAC)"

mac-test: ## Compile the Mac app's key and history checks on the Mac over SSH and run them (MAC=ssh-host)
	@test -n "$(MAC)" || { echo 'Name the Mac: make mac-test MAC=<ssh host>' >&2; exit 1; }
	@tar -C "$(ROOT)/mac/app" -cf - Sources Tests | ssh "$(MAC)" 'D=$$(mktemp -d) && tar -xf - -C "$$D" && "$$D/Tests/run.sh"; rc=$$?; rm -rf "$$D"; exit $$rc'

mac-install: ## Build the Mac app over SSH and install it in the Mac's Applications (MAC=ssh-host)
	@test -n "$(MAC)" || { echo 'Name the Mac: make mac-install MAC=<ssh host>' >&2; exit 1; }
	@bash "$(ROOT)/mac/app/remote-build.sh" "$(MAC)" --install

.PHONY: config
config: ## Edit the central private settings file; restart to apply changes
	@"$(ROOT)/bin/whisper-ptt" config
