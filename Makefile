# Common tasks. Run `make help` for the list.
.PHONY: help test test-relay driver helper install-mac install-iphone uninstall-mac clean

help:
	@echo "make test            run all unit tests (Swift packages and the audio driver)"
	@echo "make test-relay      run the relay tests (needs Node.js 22.18 or later)"
	@echo "make install-mac     build and install the Phone Mic device and the Mac helper"
	@echo "make install-iphone  build, sign and install the iPhone app on a connected iPhone"
	@echo "make uninstall-mac   remove the Mac helper and the Phone Mic device"
	@echo "make helper          build the Mac helper app into .build/MacHost.app (no install)"
	@echo "make driver          build the Phone Mic driver into .build/driver (no install)"
	@echo "make clean           delete build output"

test:
	swift test
	Driver/PhoneMic/build.sh test

test-relay:
	cd Relay && npm ci && npm test

driver:
	Driver/PhoneMic/build.sh

helper:
	scripts/package-machost.sh

install-mac:
	scripts/install-mac.sh

install-iphone:
	scripts/install-iphone.sh

uninstall-mac:
	scripts/uninstall-mac.sh

clean:
	rm -rf .build
