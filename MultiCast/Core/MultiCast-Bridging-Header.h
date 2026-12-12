// Exposes the real-time C core to Swift. Swift only calls these from
// non-real-time threads (setup, control, stats polling).
#include "mc_core.h"
#include "mc_coreaudio.h"
