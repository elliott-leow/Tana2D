#pragma once

/* One window list can contain many windows on the same Space. Resolving
 * its display and Mission Control index involves several WindowServer
 * round trips. Reuse them within this response only, never across events. */
struct window_query_space {
    uint64_t sid;
    int display, index;
    bool visible, has_display, has_index, has_visible;
};

struct window_query {
    struct window_query_space spaces[16];
    unsigned count;
};

static inline struct window_query_space *window_query_lookup(struct window_query *query, uint64_t sid)
{
    for (unsigned i = 0; i < query->count; ++i)
        if (query->spaces[i].sid == sid) return &query->spaces[i];

    unsigned limit = sizeof(query->spaces) / sizeof(*query->spaces);
    unsigned slot = query->count < limit ? query->count++ : sid % limit;
    query->spaces[slot] = (struct window_query_space) { .sid = sid };
    return &query->spaces[slot];
}

static inline int window_query_display(struct window_query *query, uint64_t sid)
{
    struct window_query_space *space = window_query_lookup(query, sid);
    if (!space->has_display) {
        space->display = display_manager_display_id_arrangement(space_display_id(sid));
        space->has_display = true;
    }
    return space->display;
}

static inline int window_query_index(struct window_query *query, uint64_t sid)
{
    struct window_query_space *space = window_query_lookup(query, sid);
    if (!space->has_index) {
        space->index = space_manager_mission_control_index(sid);
        space->has_index = true;
    }
    return space->index;
}

static inline bool window_query_visible(struct window_query *query, uint64_t sid)
{
    struct window_query_space *space = window_query_lookup(query, sid);
    if (!space->has_visible) {
        space->visible = space_is_visible(sid);
        space->has_visible = true;
    }
    return space->visible;
}
