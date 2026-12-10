// Run with a test build of one backend (-DCASSOTIS_LM_TEST_BARRIERS).
#include "../../../macos/src/host/native/nc_lm_metrics.h"
#include <dlfcn.h>
#include <algorithm>
#include <array>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <future>
#include <mutex>
#include <stdexcept>
#include <string>
#include <tuple>
using namespace std::chrono_literals;
namespace {
std::mutex barrierLock;
std::condition_variable changed;
thread_local int role = 0;
bool holding = false, waiting = false, submitted = false, release = false;
void hook(int point) {
    std::unique_lock lock(barrierLock);
    if (role == 2 && point == 1) {
        waiting = true;
        changed.notify_all();
        return;
    }
    if (!((role == 1 && point == 2) || (role == 3 && point == 3))) return;
    (role == 1 ? holding : submitted) = true;
    changed.notify_all();
    if (!changed.wait_for(lock, 5s, [] { return release; })) throw std::runtime_error("barrier release timed out");
}
void awaitFlag(bool& flag) {
    std::unique_lock lock(barrierLock);
    if (!changed.wait_for(lock, 5s, [&] { return flag; })) throw std::runtime_error("barrier entry timed out");
}
void resume() {
    std::lock_guard lock(barrierLock);
    release = true;
    changed.notify_all();
}
template<class T> T symbol(void* lib, const char* name) {
    auto p = reinterpret_cast<T>(dlsym(lib,name));
    if (!p) throw std::runtime_error(name);
    return p;
}
void check(bool ok) { if(!ok) throw std::runtime_error("cancellation or cache recovery mismatch"); }
}
int main(int argc, char** argv) {
    if(argc!=4) return 2;
    auto lib=dlopen(argv[1],RTLD_NOW|RTLD_LOCAL);
    if(!lib) throw std::runtime_error(dlerror());
    auto create=symbol<void*(*)(const char*,int,char*,int)>(lib,"nc_lm_create");
    auto destroy=symbol<void(*)(void*)>(lib,"nc_lm_destroy");
    auto bind=symbol<const int32_t*(*)(const int32_t*)>(lib,"nc_lm_bind_cancel_v1");
    auto install=symbol<void(*)(void(*)(int))>(lib,"nc_lm_test_barrier");
    auto snapshot=symbol<decltype(&nc_lm_snapshot_v1)>(lib,"nc_lm_snapshot_v1");
    symbol<decltype(&nc_lm_measure_v1)>(lib,"nc_lm_measure_v1")(1);
    using Continue=int(*)(void*,const char16_t*,const char16_t*,int,char16_t*,int,float*,int,char*,int);
    auto cont=symbol<Continue>(lib,"nc_lm_continue");
    char error[512]{};
    void* a=create(argv[2],1,error,sizeof error);
    void* b=create(argv[2],1,error,sizeof error);
    if(!a || !b) throw std::runtime_error(error);
    auto graphs=[&] { nc_lm_metrics_v1 m{}; snapshot(&m); return m.values[NC_LM_CONTINUE][NC_LM_GRAPHS]; };
    struct Output { int count; std::array<char16_t,7> text{}; std::array<float,3> logp{}; };
    int32_t flag=0;
    auto run=[&](int id,void* h,const int32_t* f) {
        role=id; auto previous=bind(f); Output result{}; char err[512]{};
        result.count=cont(h,u"今天",u"努力",3,result.text.data(),7,result.logp.data(),0,err,sizeof err);
        bind(previous); return result;
    };
    using Score = int(*)(void*, const char16_t*, const char16_t* const*, int, int, int, float*, int, char*, int);
    auto score = symbol<Score>(lib, "nc_lm_score");
    auto scoreGraphs = [&] {
        nc_lm_metrics_v1 m{};
        snapshot(&m);
        return m.values[NC_LM_SCORE][NC_LM_GRAPHS];
    };
    auto memoScore = [&] {
        const char16_t* words[] = {u"明天"};
        float value = 0;
        check(score(b, u"今天", words, 1, 1, 0, &value, 0, error, sizeof error) == 1);
        return value;
    };
    const float cachedScore = memoScore();
    const auto warmedGraphs = scoreGraphs();
    check(memoScore() == cachedScore && scoreGraphs() == warmedGraphs);
    const auto reference=run(0,a,nullptr);
    check(reference.count==3);
    install(hook);
    if (std::string(argv[3])=="coreml") {
        auto n=graphs();
        auto first=std::async(std::launch::async,run,1,a,nullptr);
        awaitFlag(holding);
        auto second=std::async(std::launch::async,run,2,b,&flag);
        awaitFlag(waiting);
        __atomic_store_n(&flag,1,__ATOMIC_RELEASE);
        resume();
        check(first.get().count==3 && second.get().count==-2 && graphs()-n==3);
    }
    release=false;
    __atomic_store_n(&flag,0,__ATOMIC_RELEASE);
    auto n=graphs();
    auto third=std::async(std::launch::async,run,3,b,&flag);
    awaitFlag(submitted);
    __atomic_store_n(&flag,1,__ATOMIC_RELEASE);
    resume();
    check(third.get().count==-2 && graphs()-n==1);
    auto recovered=run(0,b,nullptr);
    check(recovered.count==3 && reference.text==recovered.text && reference.logp==recovered.logp);
    check(memoScore() == cachedScore && scoreGraphs() == warmedGraphs);

    using Correct = int(*)(void*, const char16_t*, const char16_t*, const uint32_t*, const int*,
                           int, char16_t*, int, float*, int, char*, int);
    auto correct = symbol<Correct>(lib, "nc_lm_correct");
    auto correction = [&](void* handle, int worker, const int32_t* cancelFlag) {
        role = worker;
        auto previous = bind(cancelFlag);
        const uint32_t allowed[] = {U'事', U'是', U'实', U'时'};
        const int offsets[] = {0, 2, 4};
        std::array<char16_t, 8> text{};
        float gain = 0;
        char message[256]{};
        int status = correct(handle, u"这是", u"事实", allowed, offsets, 3, text.data(),
                             int(text.size()), &gain, 0, message, sizeof message);
        bind(previous);
        return std::tuple{status, text, gain};
    };
    const auto expected = correction(a, 0, nullptr);
    check(std::get<0>(expected) >= 0);
    submitted = release = false;
    __atomic_store_n(&flag, 0, __ATOMIC_RELEASE);
    auto interrupted = std::async(std::launch::async, correction, b, 3, &flag);
    awaitFlag(submitted);
    __atomic_store_n(&flag, 1, __ATOMIC_RELEASE);
    resume();
    check(std::get<0>(interrupted.get()) == -2);
    check(correction(b, 0, nullptr) == expected);
    check(memoScore() == cachedScore && scoreGraphs() == warmedGraphs);
    install(nullptr); destroy(a); destroy(b); dlclose(lib);
    std::puts("barriers, physical graph count, cancellation and retry passed");
}
