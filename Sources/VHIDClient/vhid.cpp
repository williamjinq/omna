// Thin C wrapper around pqrs::karabiner::driverkit::virtual_hid_device_service::client
// so the Swift helper can drive the Karabiner DriverKit virtual keyboard.
#include "BosunVHID.h"

#include <memory>
#include <mutex>
#include <optional>
#include <pqrs/karabiner/driverkit/virtual_hid_device_driver.hpp>
#include <pqrs/karabiner/driverkit/virtual_hid_device_service.hpp>
#include <pqrs/osx/autorelease_pool.hpp>

namespace service = pqrs::karabiner::driverkit::virtual_hid_device_service;
namespace report = pqrs::karabiner::driverkit::virtual_hid_device_driver::hid_report;

namespace {
std::mutex mutex;
std::unique_ptr<service::client> client;
using connection_t = decltype(std::declval<service::client&>().connect(service::client::handlers{}));
std::optional<connection_t> connection;
bool dispatcher_ready = false;

template <typename Report>
void post(Report& r) {
  std::lock_guard<std::mutex> lock(mutex);
  if (client) {
    client->async_post_report(r);
  }
}

template <typename Report>
void fill_keys(Report& r, const uint16_t* keys, int count) {
  for (int i = 0; i < count && keys; ++i) {
    r.keys.insert(keys[i]);
  }
}
} // namespace

extern "C" {

void bvhid_start(BVHIDCallback callback, void* context) {
  std::lock_guard<std::mutex> lock(mutex);
  if (client) {
    return;
  }
  if (!dispatcher_ready) {
    pqrs::dispatcher::extra::initialize_shared_dispatcher(
        pqrs::osx::autorelease_pool::execute_with_autorelease_pool);
    dispatcher_ready = true;
  }
  client = std::make_unique<service::client>();
  auto* raw = client.get();
  auto emit = [callback, context](BVHIDEvent event, int value, const std::string& message) {
    callback(event, value, message.empty() ? nullptr : message.c_str(), context);
  };
  connection.emplace(raw->connect({
      .warning_reported = [emit](auto&& message) { emit(BVHIDEventWarning, 0, message); },
      .connected = [emit, raw] {
        emit(BVHIDEventConnected, 0, "");
        service::virtual_hid_keyboard_parameters parameters;
        parameters.set_country_code(pqrs::hid::country_code::us);
        raw->async_virtual_hid_keyboard_initialize(parameters);
      },
      .connect_failed = [emit](auto&& error_code) { emit(BVHIDEventConnectFailed, error_code.value(), error_code.message()); },
      .closed = [emit] { emit(BVHIDEventClosed, 0, ""); },
      .error_occurred = [emit](auto&& error_code) { emit(BVHIDEventError, error_code.value(), error_code.message()); },
      .driver_activated = [emit](auto&& value) { emit(BVHIDEventDriverActivated, value ? 1 : 0, ""); },
      .driver_connected = [emit](auto&& value) { emit(BVHIDEventDriverConnected, value ? 1 : 0, ""); },
      .driver_version_mismatched = [emit](auto&& value) { emit(BVHIDEventDriverVersionMismatched, value ? 1 : 0, ""); },
      .virtual_hid_keyboard_ready = [emit](auto&& value) { emit(BVHIDEventKeyboardReady, value ? 1 : 0, ""); },
  }));
  raw->async_start();
}

void bvhid_stop(void) {
  std::unique_ptr<service::client> old;
  {
    std::lock_guard<std::mutex> lock(mutex);
    connection.reset();
    old = std::move(client);
  }
  old.reset();
}

void bvhid_post_keyboard(uint8_t modifiers, const uint16_t* keys, int count) {
  report::keyboard_input r;
  for (int bit = 0; bit < 8; ++bit) {
    if (modifiers & (1 << bit)) {
      r.modifiers.insert(static_cast<report::modifier>(1 << bit));
    }
  }
  fill_keys(r, keys, count);
  post(r);
}

void bvhid_post_consumer(const uint16_t* keys, int count) {
  report::consumer_input r;
  fill_keys(r, keys, count);
  post(r);
}

void bvhid_post_apple_vendor_keyboard(const uint16_t* keys, int count) {
  report::apple_vendor_keyboard_input r;
  fill_keys(r, keys, count);
  post(r);
}

void bvhid_post_apple_vendor_top_case(const uint16_t* keys, int count) {
  report::apple_vendor_top_case_input r;
  fill_keys(r, keys, count);
  post(r);
}

void bvhid_post_generic_desktop(const uint16_t* keys, int count) {
  report::generic_desktop_input r;
  fill_keys(r, keys, count);
  post(r);
}

void bvhid_reset(void) {
  std::lock_guard<std::mutex> lock(mutex);
  if (client) {
    client->async_virtual_hid_keyboard_reset();
  }
}

int bvhid_client_protocol_version(void) {
  return type_safe::get(pqrs::karabiner::driverkit::client_protocol_version::embedded_client_protocol_version);
}

} // extern "C"
