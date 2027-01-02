CC = xcrun clang
TANA2D_VERSION := $(shell awk '/^\#define TANA2D_VERSION / {gsub(/"/, "", $$3); print $$3}' src/horizontal.h)
CFLAGS = -std=c11 -Wall -Wextra -O2 -g -fno-objc-arc -fvisibility=hidden -mmacosx-version-min=14.0
# Private frameworks are a link-time search path only: as a header path, the
# headerless private Network.framework shadows the public one WebKit imports.
FRAMEWORKS = -Wl,-F/System/Library/PrivateFrameworks -framework Carbon -framework Cocoa -framework CoreServices -framework CoreVideo -framework QuartzCore -framework SkyLight -framework ServiceManagement -framework Security -framework UniformTypeIdentifiers -framework WebKit
SOURCES = vendor/yabai/src/manifest.m vendor/yabai/src/osax/payload_bin.c vendor/yabai/src/osax/loader_bin.c
HEADERS = $(shell find src vendor/yabai/src -name '*.h' -o -name '*.c' -o -name '*.m')
OSAX_DEPS = $(wildcard vendor/yabai/src/osax/*.m vendor/yabai/src/osax/*.h vendor/yabai/src/misc/*.h)

.PHONY: all universal verify-release test test-live-clock test-input-shape test-live-input-shape-service test-plane-visibility-failure test-menu-focus-guard bench clean
all: build/tana2d
universal: build/universal/tana2d
	xcrun lipo $< -verify_arch arm64
	xcrun lipo $< -verify_arch x86_64
verify-release: universal
	TANA2D_NOTARIZE=0 scripts/release.sh --no-build --output build/verification
	scripts/verify-release.sh
vendor/yabai/src/osax/payload_bin.c: $(OSAX_DEPS)
	$(MAKE) -B -C vendor/yabai ./src/osax/payload_bin.c
# The vendored generation step writes both files. This dependency prevents two
# parallel recipes from compiling and overwriting the same generated payload.
vendor/yabai/src/osax/loader_bin.c: vendor/yabai/src/osax/payload_bin.c
	@test -f $@ || $(MAKE) -B -C vendor/yabai ./src/osax/loader_bin.c
build/universal/tana2d: ARCH_FLAGS = -arch arm64 -arch x86_64
build/tana2d build/universal/tana2d: $(SOURCES) $(HEADERS) Makefile
	mkdir -p $(@D)
	$(CC) $(CFLAGS) $(ARCH_FLAGS) -Wl,-source_version,$(TANA2D_VERSION) $(SOURCES) $(FRAMEWORKS) -o $@
build/tana2d-fixture-only: $(SOURCES) $(HEADERS)
	mkdir -p build
	$(CC) $(CFLAGS) -DHWM_TEST_FIXTURE_ONLY=1 $(SOURCES) $(FRAMEWORKS) -o $@
# Manages the real desktop and additionally accepts replayed trackpad swipes
# for live motion tests. Never install or package this build.
build/tana2d-replay: $(SOURCES) $(HEADERS)
	mkdir -p build
	$(CC) $(CFLAGS) -DHWM_TEST_INPUT_REPLAY=1 $(SOURCES) $(FRAMEWORKS) -o $@
build/desktop_motion_probe: tests/desktop_motion_probe.m
	mkdir -p build
	$(CC) -fobjc-arc tests/desktop_motion_probe.m -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -o $@
test-live-clock:
	mkdir -p build
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fblocks tests/live_clock.m -framework Cocoa -framework QuartzCore -o build/live_clock
	./build/live_clock
test:
	mkdir -p build
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_budget_order_test.c -o build/plane_budget_order_test
	./build/plane_budget_order_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fblocks -fsanitize=address,undefined tests/plane_clock_test.m -framework Cocoa -framework QuartzCore -o build/plane_clock_test
	./build/plane_clock_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/manager_lock_test.c -o build/manager_lock_test
	./build/manager_lock_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/firefox_recovery_test.c -o build/firefox_recovery_test
	./build/firefox_recovery_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/plane_late_restore_test.m -framework Foundation -o build/plane_late_restore_test
	./build/plane_late_restore_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/plane_values_test.m -framework Cocoa -o build/plane_values_test
	./build/plane_values_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/window_query_test.c -o build/window_query_test
	./build/window_query_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/window_readback_test.m -framework Cocoa -o build/window_readback_test
	./build/window_readback_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/daemon_request_test.c -o build/daemon_request_test
	./build/daemon_request_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fblocks -fsanitize=address,undefined tests/daemon_response_test.c -o build/daemon_response_test
	./build/daemon_response_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/plane_state_writer_test.m -framework Cocoa -o build/plane_state_writer_test
	./build/plane_state_writer_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fsanitize=address,undefined tests/plane_arrangement_test.m -framework Cocoa -o build/plane_arrangement_test
	./build/plane_arrangement_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined tests/plane_history_test.c -o build/plane_history_test
	./build/plane_history_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined tests/plane_spatial_test.c -o build/plane_spatial_test
	./build/plane_spatial_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined tests/plane_snap_speed_test.c -o build/plane_snap_speed_test
	./build/plane_snap_speed_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined tests/plane_group_geometry_test.c -o build/plane_group_geometry_test
	./build/plane_group_geometry_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined tests/plane_groups_test.m -framework Cocoa -o build/plane_groups_test
	./build/plane_groups_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/window_admission_test.c -o build/window_admission_test
	./build/window_admission_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/plane_fullscreen_test.m -framework Cocoa -o build/plane_fullscreen_test
	./build/plane_fullscreen_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fsanitize=address,undefined tests/plane_satellite_test.m -framework Cocoa -o build/plane_satellite_test
	./build/plane_satellite_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/native_zoom_test.m -framework Cocoa -o build/native_zoom_test
	./build/native_zoom_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_snapshot_test.m -framework Cocoa -o build/plane_snapshot_test
	./build/plane_snapshot_test
	$(MAKE) test-input-shape
	$(CC) -std=c99 -Wall -Wextra -Werror -fsanitize=address,undefined -g tests/strip_geometry_test.c -o build/strip_geometry_test
	./build/strip_geometry_test
	$(CC) -std=c99 -Wall -Wextra -Werror -fsanitize=address,undefined -g tests/sa_transport_test.c -o build/sa_transport_test
	./build/sa_transport_test
	$(CC) -std=c99 -Wall -Wextra -Werror -fsanitize=address,undefined -g tests/strip_columns_test.c -o build/strip_columns_test
	./build/strip_columns_test
	$(CC) -std=c99 -Wall -Wextra -Werror -fsanitize=address,undefined -g tests/overview_geometry_test.c -o build/overview_geometry_test
	./build/overview_geometry_test
	$(CC) -std=c99 -Wall -Wextra -Werror -fsanitize=address,undefined -g tests/plane_geometry_test.c -o build/plane_geometry_test
	./build/plane_geometry_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_gesture_test.c -o build/plane_gesture_test
	./build/plane_gesture_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_click_intent_test.c -o build/plane_click_intent_test
	./build/plane_click_intent_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fsanitize=address,undefined -g tests/plane_click_scroll_test.m -framework Cocoa -o build/plane_click_scroll_test
	./build/plane_click_scroll_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_pan_resample_test.c -o build/plane_pan_resample_test
	./build/plane_pan_resample_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_pinch_test.c -o build/plane_pinch_test
	./build/plane_pinch_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_pinch_zone_test.c -o build/plane_pinch_zone_test
	./build/plane_pinch_zone_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_displays_test.c -o build/plane_displays_test
	./build/plane_displays_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/plane_displays_load_test.m -framework Cocoa -o build/plane_displays_load_test
	./build/plane_displays_load_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/plane_recovery_test.m -framework Cocoa -o build/plane_recovery_test
	./build/plane_recovery_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/plane_quit_restore_test.m -framework Cocoa -o build/plane_quit_restore_test
	./build/plane_quit_restore_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/plane_displays_rehome_test.m -framework Cocoa -o build/plane_displays_rehome_test
	./build/plane_displays_rehome_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/plane_new_window_test.m -framework Cocoa -o build/plane_new_window_test
	./build/plane_new_window_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/plane_commands_test.m -framework Cocoa -o build/plane_commands_test
	./build/plane_commands_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fsanitize=address,undefined tests/plane_desktop_shortcut_test.m -framework Cocoa -o build/plane_desktop_shortcut_test
	./build/plane_desktop_shortcut_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fsanitize=address,undefined tests/plane_return_menu_test.m -framework Cocoa -o build/plane_return_menu_test
	./build/plane_return_menu_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_displays_place_test.m -framework Cocoa -o build/plane_displays_place_test
	./build/plane_displays_place_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fsanitize=address,undefined -g tests/plane_saved_display_test.m -framework Cocoa -o build/plane_saved_display_test
	./build/plane_saved_display_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fsanitize=address,undefined -g tests/plane_transition_failure_test.m -framework Cocoa -o build/plane_transition_failure_test
	./build/plane_transition_failure_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fsanitize=address,undefined -g tests/plane_navigation_loan_test.m -framework Cocoa -o build/plane_navigation_loan_test
	./build/plane_navigation_loan_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fsanitize=address,undefined -g tests/plane_navigation_test.m -framework Cocoa -o build/plane_navigation_test
	./build/plane_navigation_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fsanitize=address,undefined -g tests/plane_displays_reconnect_test.m -framework Cocoa -o build/plane_displays_reconnect_test
	./build/plane_displays_reconnect_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined tests/plane_multitouch_test.m -framework Cocoa -o build/plane_multitouch_test
	./build/plane_multitouch_test
	$(CC) -std=gnu11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_transform_test.m -framework Cocoa -o build/plane_transform_test
	./build/plane_transform_test
	$(CC) -std=gnu11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_presentation_test.m -framework Cocoa -o build/plane_presentation_test
	./build/plane_presentation_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -g tests/strip_runtime_test.m -framework Cocoa -o build/strip_runtime_test
	./build/strip_runtime_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fsanitize=address,undefined -g tests/window_transitions_retry_test.m -framework Cocoa -o build/window_transitions_retry_test
	./build/window_transitions_retry_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_native_drag_test.m -framework Cocoa -o build/plane_native_drag_test
	./build/plane_native_drag_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fblocks -fsanitize=address,undefined -g tests/plane_ax_cancel_test.m -framework Cocoa -o build/plane_ax_cancel_test
	./build/plane_ax_cancel_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc -fblocks -fsanitize=address,undefined -g tests/plane_ax_title_test.m -framework Cocoa -framework QuartzCore -o build/plane_ax_title_test
	./build/plane_ax_title_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_snap_runtime_test.m -framework Cocoa -o build/plane_snap_runtime_test
	./build/plane_snap_runtime_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_tile_runtime_test.m -framework Cocoa -o build/plane_tile_runtime_test
	./build/plane_tile_runtime_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -DHWM_TILE_RESTORE_MAX=3 -g tests/plane_tile_runtime_test.m -framework Cocoa -o build/plane_tile_capacity_test
	./build/plane_tile_capacity_test --capacity
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_tile_intent_test.c -o build/plane_tile_intent_test
	./build/plane_tile_intent_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_tidy_test.c -o build/plane_tidy_test
	./build/plane_tidy_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/plane_push_test.c -o build/plane_push_test
	./build/plane_push_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -fblocks -g tests/strip_visibility_discovery_test.m -framework Cocoa -o build/strip_visibility_discovery_test
	./build/strip_visibility_discovery_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -O2 tests/strip_feedback_snapshot_test.m -framework Cocoa -o build/strip_feedback_snapshot_test
	./build/strip_feedback_snapshot_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_batch_recovery_test.m -framework Cocoa -o build/plane_batch_recovery_test
	./build/plane_batch_recovery_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_input_queue_test.m -framework Cocoa -o build/plane_input_queue_test
	./build/plane_input_queue_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_selection_visibility_test.m -framework Cocoa -o build/plane_selection_visibility_test
	./build/plane_selection_visibility_test
	$(MAKE) test-plane-visibility-failure
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_border_test.m -framework Cocoa -o build/plane_border_test
	./build/plane_border_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_labels_test.m -framework Cocoa -o build/plane_labels_test
	./build/plane_labels_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_preview_test.m -framework Cocoa -o build/plane_preview_test
	./build/plane_preview_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_resize_session_test.m -framework Cocoa -o build/plane_resize_session_test
	./build/plane_resize_session_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_lifecycle_test.m -framework Cocoa -o build/plane_lifecycle_test
	./build/plane_lifecycle_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -Wno-unused-variable -fsanitize=address,undefined -g tests/mouse_capture_test.m -framework Cocoa -o build/mouse_capture_test
	./build/mouse_capture_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc tests/overview_input_test.m -framework Cocoa -framework QuartzCore -o build/overview_input_test
	./build/overview_input_test
	$(CC) -Wall -Wextra -Werror -fno-objc-arc -framework Cocoa -I src src/tana_config.m tests/tana_config_test.m -o build/tana_config_test
	./build/tana_config_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/strip_workflow_model_test.c -o build/strip_workflow_model_test
	./build/strip_workflow_model_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/strip_workflow_runtime_test.m -framework Cocoa -o build/strip_workflow_runtime_test
	./build/strip_workflow_runtime_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fsanitize=address,undefined tests/strip_history_test.m -framework Cocoa -o build/strip_history_test
	./build/strip_history_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fblocks tests/accessibility_test.m -framework Cocoa -framework QuartzCore -o build/accessibility_test
	./build/accessibility_test
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fno-objc-arc tests/desktop_preferences_test.m -framework Foundation -o build/desktop_preferences_test
	./build/desktop_preferences_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fblocks -fsanitize=address,undefined tests/tana_install_test.m -framework Foundation -o build/tana_install_test
	./build/tana_install_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fblocks tests/setup_test.m -framework Cocoa -framework ServiceManagement -framework UniformTypeIdentifiers -framework QuartzCore -framework WebKit -o build/setup_test
	./build/setup_test
	$(CC) -fobjc-arc -Wall -Wextra -Werror tests/settings_ui_test.m -framework Cocoa -framework WebKit -o build/settings_ui_test
	./build/settings_ui_test
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc -fblocks tests/plane_controls_test.m -framework Cocoa -framework QuartzCore -o build/plane_controls_test
	./build/plane_controls_test
	$(MAKE) test-menu-focus-guard
	python3 -m unittest discover -s tests -p 'test_*.py'
test-menu-focus-guard:
	mkdir -p build
	$(CC) -std=c11 -Wall -Wextra -Werror -fno-objc-arc tests/menu_focus_guard_test.m -framework Cocoa -o build/menu_focus_guard_test
	./build/menu_focus_guard_test
test-input-shape:
	mkdir -p build
	$(CC) -std=gnu11 -Wall -Wextra -Werror -fsanitize=address,undefined tests/input_shape_test.m -framework Cocoa -o build/input_shape_test
	./build/input_shape_test
test-live-input-shape-service:
	mkdir -p build
	$(CC) -fobjc-arc -Wall -Wextra -Werror -Wno-unused-function -Wno-unused-variable tests/live_input_shape_service.m -framework Cocoa -framework ApplicationServices -F/System/Library/PrivateFrameworks -framework SkyLight -o build/live_input_shape_service
	./build/live_input_shape_service
test-plane-visibility-failure:
	mkdir -p build
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -fsanitize=address,undefined -g tests/plane_visibility_failure_test.m -framework Cocoa -o build/plane_visibility_failure_test
	./build/plane_visibility_failure_test
bench:
	mkdir -p build
	$(CC) -std=c11 -Wall -Wextra -Werror -O2 tests/performance_bench.c -o build/performance_bench
	./build/performance_bench
	$(CC) -std=c11 -Wall -Wextra -Werror -O2 tests/plane_snap_bench.c -o build/plane_snap_bench
	./build/plane_snap_bench
	$(CC) -std=c11 -Wall -Wextra -Werror -Wno-unused-function -O2 tests/plane_tile_runtime_test.m -framework Cocoa -o build/plane_tile_bench
	./build/plane_tile_bench --bench
clean:
	rm -f build/tana2d build/universal/tana2d build/strip_geometry_test

.PHONY: live-tools live-menu-focus
live-tools:
	mkdir -p build/Tana2DFixture.app/Contents/MacOS
	$(CC) -fno-objc-arc tests/plane_fixture.m -framework Cocoa -framework QuartzCore -o build/Tana2DFixture.app/Contents/MacOS/plane_fixture
	cp build/Tana2DFixture.app/Contents/MacOS/plane_fixture build/Tana2DFixture.app/Contents/MacOS/Tana2DFixture
	python3 scripts/fixture_plist.py build/Tana2DFixture.app/Contents/Info.plist
	$(CC) tests/window_metrics.m -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -o build/window_metrics
	$(CC) tests/plane_gesture_probe.m -framework Cocoa -o build/plane_gesture_probe
	$(CC) tests/plane_pointer_probe.m -framework Cocoa -o build/plane_pointer_probe
	$(CC) tests/plane_hit_probe.m -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -o build/plane_hit_probe
	$(CC) tests/stationary_hover_probe.m -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -o build/stationary_hover_probe
	$(CC) tests/native_stability_probe.m -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -o build/native_stability_probe
	$(CC) -fno-objc-arc -fblocks tests/live_input_projection.m -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -o build/live_input_projection

	$(CC) -fno-objc-arc tests/live_transform_transaction.m -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -o build/live_transform_transaction
	$(CC) -Wno-unused-function -fno-objc-arc tests/live_helper_bounds_lock.m -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -o build/live_helper_bounds_lock

	$(CC) -Wno-unused-function -fobjc-arc -fblocks tests/live_native_projection.m -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -o build/live_native_projection

	$(CC) -Wno-unused-function -fobjc-arc tests/live_helper_batch.m -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -o build/live_helper_batch

	$(CC) -Wno-unused-function tests/live_drag_transaction.m -framework Cocoa -F/System/Library/PrivateFrameworks -framework SkyLight -o build/live_drag_transaction

live-menu-focus:
	mkdir -p build
	$(CC) -fno-objc-arc -fblocks tests/live_menu_focus.m -framework Cocoa -framework QuartzCore -o build/live_menu_focus
