CACHE_TEST_ROOT := $(BUILD_ROOT)/tests/macOS/cache-worker
CACHE_TEST_SOURCES := $(SOURCE_ROOT)/tests/macOS/CacheWorkerTests.m \
  $(addprefix $(DAEMON_SOURCE_ROOT)/,$(SYNC_COMMON_SOURCES) $(MAC_SYNC_SOURCES) RCLogger.m RCStatus.m RCMailProxy.c) \
  $(SHARED_SOURCE_ROOT)/RCICloudCredentials.m $(SHARED_SOURCE_ROOT)/RCDAVSettings.m
CACHE_TEST_INPUTS := $(CACHE_TEST_SOURCES) $(DAEMON_SOURCE_ROOT)/main.m \
  $(wildcard $(DAEMON_SOURCE_ROOT)/*.h) $(wildcard $(SHARED_SOURCE_ROOT)/*.h)
$(CACHE_TEST_ROOT)/ppc: $(CACHE_TEST_INPUTS) $(PPC_SHARED_LIBRARY) $(ICAL_PPC_LIBRARY) $(LIBVC_PPC_LIBRARY)
	@mkdir -p "$(dir $@)"
	MACOSX_DEPLOYMENT_TARGET=10.4 $(PPC_CC) $(COMMON_FLAGS) $(OPT_FLAGS) \
	  -I$(DAEMON_SOURCE_ROOT) -I$(SDK)/usr/include/libxml2 $(ICAL_FLAGS) \
	  -I$(ICAL_ROOT)/libical-ppc/src -I$(ALTIVECCORE_ROOT)/include -I$(ALTIVECCOCOA_ROOT)/include \
	  -arch ppc -isysroot "$(SDK)" $(CACHE_TEST_SOURCES) $(PPC_SHARED_LIBRARY) \
	  $(ALTIVECCOCOA_ROOT)/lib/libAltivecCocoa.a $(DAEMON_PPC_ALTIVECCORE) \
	  $(ICAL_PPC_LIBRARY) $(LIBVC_PPC_LIBRARY) $(DAEMON_LINK_FLAGS) -o "$@"
$(CACHE_TEST_ROOT)/x86_64: $(CACHE_TEST_INPUTS) $(BUILD_ROOT)/macOS/$(CONFIG)/libRetroCloudShared/Intermediates/x86_64/libRetroCloudShared.a $(ICAL_x86_64_LIBRARY) $(LIBVC_x86_64_LIBRARY)
	@mkdir -p "$(dir $@)"
	$(MODERN_x86_64_CC) $(MODERN_x86_64_FLAGS) -Wno-deprecated-declarations -Wno-semicolon-before-method-body \
	  -I$(DAEMON_SOURCE_ROOT) -I$(MODERN_SDK)/usr/include/libxml2 $(ICAL_FLAGS) \
	  -I$(ICAL_ROOT)/libical-x86_64/src -I$(ALTIVECCORE_ROOT)/include -I$(ALTIVECCOCOA_ROOT)/include \
	  $(CACHE_TEST_SOURCES) $(BUILD_ROOT)/macOS/$(CONFIG)/libRetroCloudShared/Intermediates/x86_64/libRetroCloudShared.a \
	  $(ALTIVECCOCOA_ROOT)/lib/libAltivecCocoa.a $(DAEMON_PPC_ALTIVECCORE) \
	  $(ICAL_x86_64_LIBRARY) $(LIBVC_x86_64_LIBRARY) $(MODERN_DAEMON_LINK) -o "$@"
build-mac-cache-tests: $(CACHE_TEST_ROOT)/ppc $(CACHE_TEST_ROOT)/x86_64
.PHONY: build-mac-cache-tests
