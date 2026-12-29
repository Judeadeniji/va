#include <napi.h>

typedef struct TSLanguage TSLanguage;

extern "C" TSLanguage *tree_sitter_va();

namespace {

Napi::Object Init(Napi::Env env, Napi::Object exports) {
  exports["name"] = Napi::String::New(env, "va");
  exports["language"] =
      Napi::External<TSLanguage>::New(env, tree_sitter_va());
  return exports;
}

} // namespace

NODE_API_MODULE(tree_sitter_va_binding, Init)
