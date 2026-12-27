# DeskVeil. Needs macOS 26, Apple silicon and the Command Line Tools. No Xcode.
#
#   make install     build, sign and install DeskVeil.app plus the desk-veil command
#   make uninstall   quit and remove both
#   make build       release binaries in build/bin.noindex/
#   make test        core invariant tests
#   make lint        shellcheck on scripts/ (needs shellcheck)
#   make clean       remove build output
#
# Options go through ARGS, for example:  make install ARGS="--app-dir $HOME/Applications --no-launch"

ARGS ?=

.PHONY: install uninstall build test lint clean

install:
	sh scripts/install.sh $(ARGS)

uninstall:
	sh scripts/uninstall.sh $(ARGS)

build:
	sh scripts/stage.sh

test:
	sh scripts/check-core.sh

lint:
	shellcheck scripts/*.sh

clean:
	rm -rf .build build
