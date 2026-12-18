#ifndef TANA2D_WINDOW_ADMISSION_H
#define TANA2D_WINDOW_ADMISSION_H

/* Secondary windows belong to another window of their application: dialogs
 * and alerts, inspectors and utility panels (AXFloatingWindow), windows
 * attached to a parent window, and app-modal windows. They float above the
 * plane next to the window they belong to; only that window is a tile.
 *
 * Accessibility roles describe app widgets inconsistently: Audition's main
 * window is AXLayoutArea/AXFloatingWindow. A window with a custom role is
 * therefore taken as a main window unless it says it is a dialog, while an
 * AXWindow must be a standard window. */
static bool window_manager_is_secondary_window(struct window *window)
{
    if (window->is_child || window->is_modal) return true;
    if (window_has_window_role(window)) return !window_is_standard(window);
    return window_is_dialog(window);
}

/* Transient surfaces are what an application shows for a moment over its
 * windows: help tags (hover tooltips), menus and popovers. Some are windows
 * of their own whose role says so, and those can be announced before they
 * are raised above the normal level, so the custom-role rule above would
 * take them for main windows. They are neither tiles nor satellites: the
 * application places them and takes them away. */
static bool window_manager_is_transient_window(struct window *window)
{
    return window_has_transient_role(window);
}

/* Movable, normal-level root windows that are neither secondary nor
 * transient join the plane, including fixed-size windows and custom-role
 * main windows. System overlays and attached child windows stay outside it.
 * A new window's level, parent and modality are confirmed once it has
 * settled (WINDOW_ADMIT) before it becomes a tile. */
static bool window_manager_is_plane_window(struct window *window)
{
    // The level is a WindowServer query; everything else is already known.
    return window->is_root && window_can_move(window) && !window_manager_is_secondary_window(window) &&
           !window_manager_is_transient_window(window) && window_level_is_standard(window);
}

/* A yabai "manage=on" rule is the one explicit override. */
static bool window_manager_may_tile(struct window *window)
{
    return window_manager_is_plane_window(window) || window_check_rule_flag(window, WINDOW_RULE_MANAGED);
}

bool window_manager_is_window_eligible(struct window *window)
{
#ifdef HWM_TEST_FIXTURE_ONLY
    if(!window->application || !window->application->name || strcmp(window->application->name,"Tana2DFixture")) return false;
#endif
    return window->is_root && (window_is_real(window) || window_manager_may_tile(window));
}
static bool window_manager_should_float_by_default(struct window *window)
{
    return window_is_sticky(window->id) ||
           !window_manager_is_plane_window(window);
}

bool window_manager_should_manage_window(struct window *window)
{
#ifdef HWM_TEST_FIXTURE_ONLY
    if(!window_manager_is_window_eligible(window)) return false;
#endif
    if (!window->is_root)                           return false;
    if (window_check_flag(window, WINDOW_FLOAT))    return false;
    if (window_is_sticky(window->id))               return false;
    if (window_check_flag(window, WINDOW_MINIMIZE)) return false;
    if (window->application->is_hidden)             return false;

    return window_manager_may_tile(window);
}

/* What window_create reads once and nothing changes later: the roles and
 * whether the window can be moved. A window these allow on the plane can
 * still be kept off it for a while by what an application changes after it
 * shows the window: its level, its Spaces, a parent, modality. Where its
 * application did not answer (window->admit_unread), they are not known
 * yet and allow it until it does (ax_window_reread). */
static bool window_manager_may_settle_as_plane_window(struct window *window)
{
    if (window->admit_unread) return window->is_root;
    return window->is_root && window_can_move(window) && !window_manager_is_transient_window(window) &&
           (window_has_window_role(window) ? window_is_standard(window) : !window_is_dialog(window));
}

/* Floated by default for what it was when it appeared (window->admit_float),
 * a main window now: the float was never the user's or a rule's. Seen live:
 * Claude's main window, put back on its Space after an update relaunch, and
 * a standard window raised for its first 100 ms, both floated for good. */
static bool window_manager_float_was_premature(struct window *window)
{
    return window->admit_float && window_check_flag(window, WINDOW_FLOAT) &&
           !window_check_flag(window, WINDOW_MINIMIZE) && !window->application->is_hidden &&
           !window_manager_should_float_by_default(window);
}

/* A new window is decided once it has settled (WINDOW_ADMIT): it becomes a
 * tile, or, if it turned out not to be a main window after all, it floats as
 * it would have had it been announced that way. One floated by default when
 * it appeared joins the plane if it has turned out to be a main window. */
enum window_admission { WINDOW_ADMISSION_UNCHANGED, WINDOW_ADMISSION_TILE, WINDOW_ADMISSION_FLOAT, WINDOW_ADMISSION_JOIN };
static enum window_admission window_manager_settled_admission(struct window *window)
{
    if (window_manager_should_manage_window(window)) return WINDOW_ADMISSION_TILE;
    if (window_manager_float_was_premature(window)) return WINDOW_ADMISSION_JOIN;
    if (!window_check_flag(window, WINDOW_FLOAT) && window_manager_should_float_by_default(window)) return WINDOW_ADMISSION_FLOAT;
    return WINDOW_ADMISSION_UNCHANGED;
}

#endif
