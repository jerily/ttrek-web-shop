PREFIX ?= /usr/local
TCLSH ?= tclsh9.1
PACKAGE_DIR = $(DESTDIR)$(PREFIX)/lib/ttrek-web-shop0.1.1
.PHONY: install test
install:
	install -d "$(PACKAGE_DIR)"
	cp -R app.json pkgIndex.tcl shop.tcl commerce.tcl widgets.tcl assets i18n library schemas sql templates defaults README.md "$(PACKAGE_DIR)/"
test:
	$(TCLSH) tests/shop.test
