#include <napi/native_api.h>
#include <memory>
#include <string>

extern "C" char* cliport_invoke(const char*);
extern "C" void cliport_free(char*);

namespace {
struct Request {
    napi_async_work work{};
    napi_deferred promise{};
    std::string request;
    std::string reply;
};

void Execute(napi_env, void* data) {
    auto& task = *static_cast<Request*>(data);
    if (char* result = cliport_invoke(task.request.c_str())) {
        task.reply.assign(result);
        cliport_free(result);
    }
}

void Complete(napi_env env, napi_status status, void* data) {
    std::unique_ptr<Request> task(static_cast<Request*>(data));
    napi_value value;
    if (status == napi_ok && !task->reply.empty() &&
        napi_create_string_utf8(env, task->reply.c_str(), task->reply.size(), &value) == napi_ok) {
        napi_resolve_deferred(env, task->promise, value);
    } else {
        napi_create_string_utf8(env, "Native task failed", NAPI_AUTO_LENGTH, &value);
        napi_reject_deferred(env, task->promise, value);
    }
    napi_delete_async_work(env, task->work);
}

napi_value Invoke(napi_env env, napi_callback_info info) {
    napi_value input, result, name;
    size_t count = 1, length = 0;
    if (napi_get_cb_info(env, info, &count, &input, nullptr, nullptr) != napi_ok || count != 1 ||
        napi_get_value_string_utf8(env, input, nullptr, 0, &length) != napi_ok || length > 8 * 1024 * 1024) {
        napi_throw_type_error(env, nullptr, "Expected a JSON command");
        return nullptr;
    }
    auto task = std::make_unique<Request>();
    task->request.resize(length + 1);
    if (napi_get_value_string_utf8(env, input, task->request.data(), length + 1, &length) != napi_ok ||
        napi_create_promise(env, &task->promise, &result) != napi_ok ||
        napi_create_string_utf8(env, "Cliport", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_async_work(env, nullptr, name, Execute, Complete, task.get(), &task->work) != napi_ok ||
        napi_queue_async_work(env, task->work) != napi_ok) {
        if (task->work) napi_delete_async_work(env, task->work);
        napi_throw_error(env, nullptr, "Cannot schedule native task");
        return nullptr;
    }
    task.release();
    return result;
}

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor command = {"invoke", nullptr, Invoke, nullptr, nullptr, nullptr, napi_default, nullptr};
    napi_define_properties(env, exports, 1, &command);
    return exports;
}
napi_module module = {1, 0, nullptr, Init, "cliport", nullptr, {nullptr}};
}
extern "C" __attribute__((constructor)) void RegisterCliport() { napi_module_register(&module); }
