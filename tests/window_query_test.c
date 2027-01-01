#include <assert.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>

static int display_calls, index_calls, visibility_calls, generation;
static uint32_t space_display_id(uint64_t sid) { ++display_calls; return (uint32_t)sid + generation; }
static int display_manager_display_id_arrangement(uint32_t did) { return (int)did + 10; }
static int space_manager_mission_control_index(uint64_t sid) { ++index_calls; return (int)sid + generation; }
static bool space_is_visible(uint64_t sid) { ++visibility_calls; return sid == 1; }
#include "../vendor/yabai/src/window_query.h"

int main(void)
{
    struct window_query query = {0};
    for(int i=0;i<200;i++) {
        uint64_t sid=i%2 ? 1 : 127;
        assert(window_query_display(&query,sid)==(int)sid+10);
        assert(window_query_index(&query,sid)==(int)sid);
        assert(window_query_visible(&query,sid)==(sid==1));
    }
    assert(display_calls==2 && index_calls==2 && visibility_calls==2);
    // A new response observes display/Space changes. Only asked-for fields
    // cost a lookup, even when the result is false or zero.
    ++generation;
    query=(struct window_query){0};
    assert(window_query_display(&query,127)==138 && display_calls==3 && index_calls==2 && visibility_calls==2);
    for(uint64_t sid=0;sid<63;sid++) {
        assert(window_query_index(&query,sid)==(int)sid+1);
        assert(window_query_visible(&query,sid)==(sid==1));
    }
    assert(window_query_display(&query,127)==138 && window_query_visible(&query,1));
    puts("Per-query display and Space lookup tests passed");
}
