#pragma once
#include <algorithm>
#include <array>
#include <cstddef>
#include <exception>
#include <thread>

namespace impact {
template<class Function>
void parallelParticles(std::size_t count,const Function& work) {
    constexpr std::size_t maxWorkers=12;
    static const std::size_t available=std::max(1u,std::thread::hardware_concurrency());
    const auto workers=std::clamp(count/512,std::size_t{1},std::min(maxWorkers,available));
    if(workers==1) {
        for(std::size_t i=0;i<count;++i) work(i);
        return;
    }
    std::array<std::exception_ptr,maxWorkers> failures{};
    const auto run=[&](std::size_t worker) {
        try {
            for(std::size_t i=count*worker/workers;i<count*(worker+1)/workers;++i) work(i);
        } catch(...) {
            failures[worker]=std::current_exception();
        }
    };
    {
        std::array<std::jthread,maxWorkers-1> threads;
        for(std::size_t worker=1;worker<workers;++worker) threads[worker-1]=std::jthread(run,worker);
        run(0);
    }
    for(const auto& failure:failures) if(failure) std::rethrow_exception(failure);
}
}
