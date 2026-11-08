# Synthetic native-store/UI variants use the same production build graph.
.PHONY: ios-native-tests build-ios-native-tests test-ios-native-stores \
  ios-ui-tests build-ios-ui-tests test-ios-ui
ios-native-tests:
	+$(MAKE) -C $(SOURCE_ROOT)/iOS-daemon release BUILD_ROOT="$(BUILD_ROOT)" OUTPUT_DIR="$(BUILD_ROOT)/tests/iOS/native-stores/release" CPPFLAGS=-DRCIOS_NATIVE_TESTS=1 RC_TEST_SOURCE="$(SOURCE_ROOT)/tests/iOS/native-stores/NativeStoreTests.m"
build-ios-native-tests: ios-native-tests
test-ios-native-stores: ios-native-tests
	TEST_HOST="$(TEST_HOST)" BUILD_ROOT="$(BUILD_ROOT)" PROJECT_ROOT="$(PROJECT_ROOT)" python3 $(SOURCE_ROOT)/tests/iOS/native-stores/run-remote.py
ios-ui-tests:
	+$(MAKE) -C $(SOURCE_ROOT)/iOS-daemon release BUILD_ROOT="$(BUILD_ROOT)" OUTPUT_DIR="$(BUILD_ROOT)/tests/iOS/UI/release" CPPFLAGS=-DRCIOS_UI_TESTS=1 RC_UI_TESTS=1 rCloud_PACKAGES=ipa rCloud_ENTITLEMENTS="$(SOURCE_ROOT)/tests/iOS/Entitlements.plist"
build-ios-ui-tests: ios-ui-tests
test-ios-ui: ios-ui-tests
	TEST_HOST="$(TEST_HOST)" BUILD_ROOT="$(BUILD_ROOT)" python3 $(SOURCE_ROOT)/tests/iOS/run-ui.py
