# Build and install the GPU Usage Monitor plugin for LXPanel.
#   make                 build gpumon.so
#   sudo make install    copy it into LXPanel's plugin directory
# The plugin directory comes from lxpanel.pc; override it with PLUGINDIR=...

CFLAGS ?= -O2 -Wall
PKGS = lxpanel gtk+-3.0 libfm-gtk3
PLUGINDIR ?= $(shell pkg-config --variable=pluginsdir lxpanel)
LXPANEL_LIBDIR := $(shell pkg-config --variable=pkglibdir lxpanel)

gpumon.so: gpumon.c
	$(CC) $(CPPFLAGS) $(CFLAGS) -fPIC -shared $(shell pkg-config --cflags $(PKGS)) -o $@ $< \
		$(LDFLAGS) $(shell pkg-config --libs $(PKGS)) -ldl -Wl,-rpath,$(LXPANEL_LIBDIR)

install: gpumon.so
	install -D -m 644 gpumon.so $(DESTDIR)$(PLUGINDIR)/gpumon.so

uninstall:
	rm -f $(DESTDIR)$(PLUGINDIR)/gpumon.so

clean:
	rm -f gpumon.so

.PHONY: install uninstall clean
