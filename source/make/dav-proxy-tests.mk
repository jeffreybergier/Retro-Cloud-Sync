DAV_TEST_SOURCES := $(SOURCE_ROOT)/tests/portable/DAVProxyTests.c \
  $(SHARED_SOURCE_ROOT)/RCHTTPMessage.c $(SHARED_SOURCE_ROOT)/RCDAVRoute.c \
  $(SHARED_SOURCE_ROOT)/RCDAVProxy.c $(SHARED_SOURCE_ROOT)/RCError.c
DAV_TEST_HEADERS := $(wildcard $(SHARED_SOURCE_ROOT)/*.h)
DAV_HOST_TEST := $(BUILD_ROOT)/tests/host/dav-proxy/DAVProxyTests
$(DAV_HOST_TEST): $(DAV_TEST_SOURCES) $(DAV_TEST_HEADERS)
	@mkdir -p "$(dir $@)"
	$(HOST_CC) -std=c99 -D_XOPEN_SOURCE=600 -Wall -Wextra -Werror \
	  -Wno-deprecated-declarations -I$(SHARED_SOURCE_ROOT) -I/usr/include/libxml2 \
	  $(DAV_TEST_SOURCES) -lcurl -lxml2 -lcrypto -lpthread -o "$@"
test-host-dav-proxy: $(DAV_HOST_TEST)
	"$(DAV_HOST_TEST)"
	python3 $(SOURCE_ROOT)/tests/portable/run-dav-proxy-tests.py "$(DAV_HOST_TEST)"
test-host: test-host-dav-proxy

DAV_MAC_ROOT := $(BUILD_ROOT)/tests/macOS/dav-proxy
$(DAV_MAC_ROOT)/ppc: $(DAV_TEST_SOURCES) $(DAV_TEST_HEADERS)
	@mkdir -p "$(dir $@)"
	MACOSX_DEPLOYMENT_TARGET=10.4 $(PPC_CC) $(COMMON_FLAGS) $(OPT_FLAGS) \
	  -I$(ALTIVECCORE_ROOT)/include -I$(ALTIVECCORE_ROOT)/include/AltivecCore \
	  -I$(SDK)/usr/include/libxml2 -arch ppc -isysroot "$(SDK)" \
	  $(DAV_TEST_SOURCES) $(DAEMON_PPC_ALTIVECCORE) $(DAEMON_LINK_FLAGS) -o "$@"
$(DAV_MAC_ROOT)/i386: $(DAV_TEST_SOURCES) $(DAV_TEST_HEADERS)
	@mkdir -p "$(dir $@)"
	MACOSX_DEPLOYMENT_TARGET=10.4 $(I386_CC) $(COMMON_FLAGS) $(OPT_FLAGS) \
	  -I$(ALTIVECCORE_ROOT)/include -I$(ALTIVECCORE_ROOT)/include/AltivecCore \
	  -I$(SDK)/usr/include/libxml2 -arch i386 -isysroot "$(SDK)" \
	  $(DAV_TEST_SOURCES) $(DAEMON_I386_ALTIVECCORE) $(DAEMON_LINK_FLAGS) -o "$@"
$(DAV_MAC_ROOT)/x86_64: $(DAV_TEST_SOURCES) $(DAV_TEST_HEADERS)
	@mkdir -p "$(dir $@)"
	$(MODERN_x86_64_CC) $(MODERN_x86_64_FLAGS) \
	  -I$(ALTIVECCORE_ROOT)/include -I$(ALTIVECCORE_ROOT)/include/AltivecCore \
	  -I$(MODERN_SDK)/usr/include/libxml2 $(DAV_TEST_SOURCES) \
	  $(DAEMON_PPC_ALTIVECCORE) $(MODERN_DAEMON_LINK) -o "$@"
build-mac-dav-tests: $(DAV_MAC_ROOT)/ppc $(DAV_MAC_ROOT)/i386 $(DAV_MAC_ROOT)/x86_64
.PHONY: test-host-dav-proxy build-mac-dav-tests
