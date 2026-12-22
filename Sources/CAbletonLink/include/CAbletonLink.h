// A small C face for Ableton Link (vendor/link, GPL v2 or later), so Swift can use it.
// Call everything from one thread at a time. Nothing here is for an audio callback: calls may block briefly.
#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PDLink PDLink;

typedef struct {
    double bpm;
    /// Beats since the downbeat at `hostSeconds`, 0..<4.
    double position;
    /// The same clock as `CACurrentMediaTime()`.
    double hostSeconds;
    /// Other apps in the session.
    uint32_t peers;
} PDLinkState;

/// Creates a session of our own. It stays off the network until enabled.
PDLink *_Nonnull PDLinkCreate(double bpm);
void PDLinkDestroy(PDLink *_Nonnull link);
void PDLinkSetEnabled(PDLink *_Nonnull link, bool enabled);
PDLinkState PDLinkRead(const PDLink *_Nonnull link);

/// Changes the tempo for every app in the session. Only ever on the user's request.
void PDLinkSetTempo(PDLink *_Nonnull link, double bpm);

/// Sets the tempo and bar position a new session starts with. Does nothing once enabled: from then on other apps may be
/// in the session, or about to join it, and it is no longer ours to move.
void PDLinkSeed(PDLink *_Nonnull link, double bpm, double position, double hostSeconds);

#ifdef __cplusplus
}
#endif
