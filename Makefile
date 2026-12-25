PREFIX ?= /usr/local
TCLSH ?= tclsh9.1
PACKAGE_DIR = $(DESTDIR)$(PREFIX)/lib/ttrek-web-shop0.2.3
.PHONY: install test
install:
	install -d "$(PACKAGE_DIR)"
	cp -R app.json pkgIndex.tcl LICENSE shop.tcl commerce.tcl delivery.tcl widgets.tcl assets i18n library api sql templates README.md "$(PACKAGE_DIR)/"
test:
	$(TCLSH) tests/shop.test
