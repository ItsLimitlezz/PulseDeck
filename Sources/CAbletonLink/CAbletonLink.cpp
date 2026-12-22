#include "CAbletonLink.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything"
#include <ableton/Link.hpp>
#pragma clang diagnostic pop

#include <cmath>

struct PDLink {
    explicit PDLink(double bpm) : link(bpm) {}
    ableton::Link link;
};

namespace {
constexpr double quantum = 4;   // PulseDeck counts in 4/4

std::chrono::microseconds micros(double seconds) {
    return std::chrono::microseconds{std::llround(seconds * 1e6)};
}
}

PDLink *PDLinkCreate(double bpm) { return new PDLink(bpm); }

void PDLinkDestroy(PDLink *link) { delete link; }

void PDLinkSetEnabled(PDLink *link, bool enabled) { link->link.enable(enabled); }

PDLinkState PDLinkRead(const PDLink *link) {
    const auto state = link->link.captureAppSessionState();
    const auto now = link->link.clock().micros();
    return {state.tempo(), state.phaseAtTime(now, quantum), double(now.count()) / 1e6, uint32_t(link->link.numPeers())};
}

void PDLinkSetTempo(PDLink *link, double bpm) {
    auto state = link->link.captureAppSessionState();
    state.setTempo(bpm, link->link.clock().micros());
    link->link.commitAppSessionState(state);
}

bool PDLinkPrepareAlone(PDLink *link, double bpm, double position, double hostSeconds) {
    if (link->link.numPeers() > 0) { return false; }
    auto state = link->link.captureAppSessionState();
    const auto time = micros(hostSeconds);
    state.setTempo(bpm, time);
    state.requestBeatAtTime(position, time, quantum);   // with a peer this would only wait for the session's own bar
    link->link.commitAppSessionState(state);
    return true;
}
