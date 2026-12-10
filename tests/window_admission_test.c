/* Production admission decisions, without querying or opening applications. */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

enum { WINDOW_FLOAT=1, WINDOW_MINIMIZE=2, WINDOW_RULE_MANAGED=4 };
struct application { bool is_hidden; };
/* role: the AX role is AXWindow. standard/dialog: the subrole is
 * AXStandardWindow / a dialog subrole; neither is a panel (AXFloatingWindow)
 * or a custom subrole. transient: the role is AXHelpTag, AXMenu, AXPopover
 * (window_has_transient_role). */
struct window {
    uint32_t id;
    struct application *application;
    bool is_root, is_child, is_modal, role, standard, dialog, transient, normal_level, movable, resizable;
    bool admit_float, admit_unread;
    unsigned flags;
    double width, height;
};
static bool sticky;
static bool window_is_sticky(uint32_t id) { (void)id; return sticky; }
static bool window_can_move(struct window *w) { return w->movable; }
static bool window_has_window_role(struct window *w) { return w->role; }
static bool window_is_standard(struct window *w) { return w->role && w->standard; }
static bool window_is_dialog(struct window *w) { return w->dialog; }
static bool window_has_transient_role(struct window *w) { return w->transient; }
/* window.c: AXWindow with a standard, floating or dialog subrole, which is
 * every AXWindow these cases describe. */
static bool window_is_real(struct window *w) { return w->role; }
static bool window_level_is_standard(struct window *w) { return w->normal_level; }
static bool window_check_flag(struct window *w,unsigned flag) { return (w->flags&flag)!=0; }
static bool window_check_rule_flag(struct window *w,unsigned flag) { return window_check_flag(w,flag); }
#include "../vendor/yabai/src/window_admission.h"

/* What window creation does with a new root window. A rule's float (the
 * flag already set) is not the default's. One it cannot tell is a window
 * (not eligible) floats, and is looked at again on the same terms. */
static void created(struct window *w)
{
    if(window_manager_is_window_eligible(w) && !window_manager_should_float_by_default(w)) return;
    if(!(w->flags&WINDOW_FLOAT)) w->admit_float=window_manager_may_settle_as_plane_window(w);
    w->flags|=WINDOW_FLOAT;
}

int main(void)
{
    struct application app={0};
    struct window startup={.id=1,.application=&app,.is_root=true,.role=true,.standard=true,
        .normal_level=true,.movable=true,.resizable=false,.width=300,.height=200};
    /* Previously creation floated this standard startup window permanently.
     * It must enter the plane while retaining its native dimensions. */
    struct window w=startup;
    created(&w);
    assert(window_manager_should_manage_window(&w));
    assert(w.width==300 && w.height==200 && !w.resizable);
    w.resizable=true; w.width=1000; w.height=800;
    assert(!window_manager_should_float_by_default(&w));
    assert(window_manager_should_manage_window(&w));

    /* Audition and other custom-role root windows must pass BOTH creation
     * eligibility and admission, without a per-app rule. No resize required.
     * Audition reports AXLayoutArea/AXFloatingWindow. */
    struct window custom=startup; custom.role=false; custom.standard=false;
    w=custom;
    assert(window_manager_is_window_eligible(&w));
    assert(!window_manager_should_float_by_default(&w));
    assert(window_manager_should_manage_window(&w));
    w.resizable=true; w.width=1710; w.height=1073;
    assert(window_manager_is_window_eligible(&w));
    assert(window_manager_should_manage_window(&w));

    /* Windows that belong to another window float and are never tiles:
     * dialogs, utility panels, attached child windows and modal windows. */
    struct window dialog=startup; dialog.standard=false; dialog.dialog=true;          /* AXWindow/AXDialog */
    struct window panel=startup; panel.standard=false;                                /* AXWindow/AXFloatingWindow */
    struct window child=startup; child.is_child=true;                                 /* WindowServer parent, AX root */
    struct window modal=startup; modal.is_modal=true;                                 /* app-modal AXStandardWindow */
    struct window custom_dialog=custom; custom_dialog.dialog=true;                    /* custom role, dialog subrole */
    struct window *secondary[]={&dialog,&panel,&child,&modal,&custom_dialog};
    for(size_t i=0;i<sizeof secondary/sizeof *secondary;i++) {
        w=*secondary[i];
        assert(window_manager_is_secondary_window(&w));
        assert(!window_manager_is_plane_window(&w));
        assert(window_manager_should_float_by_default(&w));
        created(&w);
        assert(!window_manager_should_manage_window(&w));
        /* Clearing the float flag (an app rule, the float toggle) is not admission. */
        w.flags&=~WINDOW_FLOAT;
        assert(!window_manager_should_manage_window(&w));
        assert(!window_manager_may_tile(&w));
    }
    /* AX dialogs and panels stay tracked (focus, floating behaviour) without
     * being tiled; custom-role dialogs are ignored like other unknown roles. */
    assert(window_manager_is_window_eligible(&dialog));
    assert(window_manager_is_window_eligible(&panel));
    assert(window_manager_is_window_eligible(&child));
    assert(!window_manager_is_window_eligible(&custom_dialog));
    /* A large or resizable dialog is still a dialog. */
    w=dialog; w.resizable=true; w.width=1200; w.height=900;
    assert(!window_manager_is_plane_window(&w));
    /* The main window those belong to is unaffected. */
    assert(!window_manager_is_secondary_window(&startup) && window_manager_is_plane_window(&startup));

    /* Raised overlays, immovable, sticky and child windows stay out. */
    w=startup; w.normal_level=false;
    assert(window_manager_should_float_by_default(&w));
    assert(!window_manager_should_manage_window(&w));
    w=startup; w.movable=false;
    assert(window_manager_should_float_by_default(&w));
    assert(!window_manager_should_manage_window(&w));
    w=startup; sticky=true;
    assert(window_manager_should_float_by_default(&w));
    assert(!window_manager_should_manage_window(&w));
    sticky=false; w.is_root=false;
    assert(!window_manager_is_window_eligible(&w));
    assert(!window_manager_should_manage_window(&w));

    /* User choices, hidden apps and minimization remain authoritative. */
    w=startup; w.flags=WINDOW_FLOAT;
    assert(!window_manager_should_manage_window(&w));
    w.flags=WINDOW_MINIMIZE;
    assert(!window_manager_should_manage_window(&w));
    w.flags=0; app.is_hidden=true;
    assert(!window_manager_should_manage_window(&w));
    app.is_hidden=false;
    /* An explicit yabai manage rule still tiles a nonstandard window. */
    w=panel; w.flags=WINDOW_RULE_MANAGED;
    assert(window_manager_may_tile(&w));
    assert(window_manager_should_manage_window(&w));
    w.flags|=WINDOW_FLOAT;
    assert(!window_manager_should_manage_window(&w));

    /* A grey hover tag (AppKit tooltip) is a root AXHelpTag window. Measured
     * live: announced at the normal level, raised to level 103 within 5 ms.
     * Even read in that gap it is not a tile, not tracked as a window to
     * focus, and does not join the plane when its float flag is cleared. */
    struct window *transients[3];
    struct window help_tag=custom; help_tag.transient=true; help_tag.width=123; help_tag.height=20;
    struct window menu=custom; menu.transient=true;                                    /* AXMenu as a window */
    struct window popover=custom; popover.transient=true; popover.resizable=true;      /* AXPopover */
    transients[0]=&help_tag; transients[1]=&menu; transients[2]=&popover;
    for(size_t i=0;i<sizeof transients/sizeof *transients;i++) {
        w=*transients[i];
        assert(w.normal_level && w.movable && w.is_root);
        assert(window_manager_is_transient_window(&w));
        assert(!window_manager_is_plane_window(&w));
        assert(!window_manager_is_window_eligible(&w));
        assert(window_manager_should_float_by_default(&w));
        created(&w);
        assert(!window_manager_should_manage_window(&w));
        w.flags&=~WINDOW_FLOAT;
        assert(!window_manager_should_manage_window(&w));
        assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_FLOAT);
    }
    /* Audition's custom-role main window is not transient. */
    assert(!window_manager_is_transient_window(&custom) && window_manager_is_plane_window(&custom));

    /* Admission is decided again once a new window has settled. Announced
     * as a normal-level standard window, it is a tile only if it still is. */
    w=startup; created(&w);
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_TILE);
    w.normal_level=false;                       /* raised after it was announced */
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_FLOAT);
    w=startup; created(&w); w.is_child=true;    /* attached to a parent after it was announced */
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_FLOAT);
    w=startup; created(&w); w.is_modal=true;    /* became app-modal after it was announced */
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_FLOAT);
    /* Floated already, or minimized or hidden meanwhile: nothing to decide. */
    w=dialog; created(&w);
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_UNCHANGED);
    w=startup; created(&w); w.flags|=WINDOW_MINIMIZE;
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_UNCHANGED);
    w=startup; created(&w); app.is_hidden=true;
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_UNCHANGED);
    app.is_hidden=false;

    /* A main window can look like something else for a moment as it appears:
     * raised (a standard window at a floating level for its first 100 ms),
     * on every Space (Claude putting its window back on its Space after an
     * update relaunch), attached or modal. Floated by default then, it is
     * decided again once settled, and joins the plane as a main window. */
    struct window announced[4];
    announced[0]=startup; announced[0].normal_level=false;
    announced[1]=startup;                                   /* sticky, below */
    announced[2]=startup; announced[2].is_child=true;
    announced[3]=startup; announced[3].is_modal=true;
    for(size_t i=0;i<sizeof announced/sizeof *announced;i++) {
        w=announced[i]; sticky=i==1;
        created(&w);
        assert(window_check_flag(&w,WINDOW_FLOAT) && w.admit_float);
        /* Still raised, on every Space, attached or modal: it stays afloat. */
        assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_UNCHANGED);
        w.normal_level=true; sticky=false; w.is_child=false; w.is_modal=false;
        assert(window_manager_float_was_premature(&w));
        assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_JOIN);
        /* Minimized or hidden meanwhile: not now. */
        w.flags|=WINDOW_MINIMIZE;
        assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_UNCHANGED);
        w.flags&=~WINDOW_MINIMIZE; app.is_hidden=true;
        assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_UNCHANGED);
        app.is_hidden=false;
        /* Floated on purpose since (the toggle, a rule, a saved layout clear
         * admit_float): the float is kept. */
        w.admit_float=false;
        assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_UNCHANGED);
    }
    sticky=false;
    /* Custom-role main windows (Audition) come back the same way. */
    w=custom; w.normal_level=false; created(&w);
    assert(w.admit_float);
    w.normal_level=true;
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_JOIN);
    /* A float a rule set before the default was asked is the rule's. */
    w=startup; w.normal_level=false; w.flags=WINDOW_FLOAT; created(&w);
    assert(!w.admit_float);
    w.normal_level=true;
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_UNCHANGED);
    /* What its roles or immobility make a non-main window never joins, even
     * at the normal level: dialogs, panels, custom-role dialogs, tooltips,
     * menus, popovers and windows that cannot be moved. */
    struct window immovable=startup; immovable.movable=false;
    struct window *never[]={&dialog,&panel,&custom_dialog,&help_tag,&menu,&popover,&immovable};
    for(size_t i=0;i<sizeof never/sizeof *never;i++) {
        w=*never[i]; created(&w);
        assert(window_check_flag(&w,WINDOW_FLOAT) && !w.admit_float);
        assert(!window_manager_may_settle_as_plane_window(&w));
        assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_UNCHANGED);
    }
    /* Its application too busy to answer as it appeared (Claude after an
     * update relaunch): no roles and not movable as far as creation knows.
     * Not taken for a window that cannot be moved: it stays afloat while
     * that is all that is known, and joins once the application answers
     * (WINDOW_REREAD) that it is a main window. */
    struct window unread=startup; unread.role=false; unread.standard=false; unread.movable=false; unread.admit_unread=true;
    w=unread; created(&w);
    assert(window_check_flag(&w,WINDOW_FLOAT) && w.admit_float);
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_UNCHANGED);
    w.role=true; w.standard=true; w.movable=true; w.admit_unread=false;
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_JOIN);
    /* Answered a dialog, or a window that cannot be moved: it stays afloat. */
    w=unread; created(&w);
    w.role=true; w.dialog=true; w.movable=true; w.admit_unread=false;
    assert(!window_manager_may_settle_as_plane_window(&w));
    w=unread; created(&w);
    w.role=true; w.standard=true; w.admit_unread=false;
    assert(!window_manager_may_settle_as_plane_window(&w));
    assert(window_manager_settled_admission(&w)==WINDOW_ADMISSION_UNCHANGED);
    /* Children and modal windows can be main windows once let go: only
     * their roles and mobility decide whether they are looked at again. */
    assert(window_manager_may_settle_as_plane_window(&child) && window_manager_may_settle_as_plane_window(&modal));
    puts("window admission tests passed");
    return 0;
}
