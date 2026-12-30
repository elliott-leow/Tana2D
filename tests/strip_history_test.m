#define main workflow_fixture_main
#include "strip_workflow_runtime_test.m"
#undef main
int main(void)
{
    @autoreleasepool {
        reset();
        hwm_undo_capture(); windows[0].strip_width = 500;
        hwm_undo_capture(); windows[0].strip_width = 600;
        assert(hwm_undo_restore() && windows[0].strip_width == 500);
        assert(hwm_undo_restore() && windows[0].strip_width == 400);
        assert(hwm_redo_restore() && windows[0].strip_width == 500);
        assert(hwm_redo_restore() && windows[0].strip_width == 600);
        assert(hwm_undo_restore() && windows[0].strip_width == 500);
        hwm_undo_capture(); windows[0].strip_width = 700;
        assert(!hwm_redo_restore());
        hwm_undo_capture(); hwm_undo_mark_maximized(1);
        assert(hwm_undo_maximized() == 1);
        hwm_undo_cancel_drag();
        assert(windows[0].strip_width == 700);
        assert(hwm_undo_restore() && windows[0].strip_width == 500);
        view.strip_target_offset+=560; hwm_plane_scale=.8;
        assert(hwm_redo_restore() && windows[0].strip_width == 700);
        view.sid=10; assert(!hwm_undo_restore());
        hwm_undo_capture(); windows[0].strip_width=910;
        assert(hwm_undo_restore() && windows[0].strip_width==700);
        view.sid=9; assert(hwm_undo_restore() && windows[0].strip_width==500);
        // A second maximize on a window that already filled its screen
        // must stop at the matching snapshot, leaving older edits alone.
        reset();
        hwm_undo_capture(); windows[0].strip_width=1000;
        hwm_undo_capture(); hwm_undo_mark_maximized(1);
        assert(!hwm_undo_restore_maximized(2) && hwm_undo_restore_maximized(1));
        assert(windows[0].strip_width==1000);
        assert(!hwm_undo_maximized() && hwm_undo_restore() && windows[0].strip_width==400);
        reset();
        hwm_undo_capture(); hwm_undo_mark_maximized(1);
        struct application replacement={.pid=app.pid+1};
        windows[0].application=&replacement;
        assert(!hwm_undo_maximized());
        assert(!hwm_undo_restore_maximized(1));
        reset();
        hwm_undo_capture(); hwm_undo_mark_maximized(1);
        windows[0].strip_width=1000;
        assert(hwm_undo_restore_maximized(1) && windows[0].strip_width==400);
        assert(hwm_redo_restore() && windows[0].strip_width==1000);
        reset();
        for(int i=0;i<50;i++) { hwm_undo_capture(); windows[0].strip_width++; }
        for(int i=0;i<32;i++) assert(hwm_undo_restore());
        assert(!hwm_undo_restore() && windows[0].strip_width==418);
        for(int i=0;i<32;i++) assert(hwm_redo_restore());
        assert(!hwm_redo_restore() && windows[0].strip_width==450);
        reset();
        hwm_undo_capture();
        /* Window 2 closes; remaining windows have been rearranged. */
        nodes[0].window_list[0]=4; nodes[1].window_list[0]=3;
        nodes[2].window_list[0]=1; nodes[2].next=NULL;
        assert(hwm_undo_restore());
        assert(nodes[0].window_list[0]==1 && nodes[1].window_list[0]==3 && nodes[2].window_list[0]==4);
        assert(hwm_redo_restore());
        assert(nodes[0].window_list[0]==4 && nodes[1].window_list[0]==3 && nodes[2].window_list[0]==1);
        reset();
        /* A stacked leaf counts as one slot, even with two saved windows. */
        nodes[0].window_list[1]=2; nodes[0].window_count=2;
        nodes[0].next=&nodes[2];
        hwm_undo_capture();
        window_node_swap_window_list(&nodes[0],&nodes[2]);
        assert(hwm_undo_restore());
        assert(nodes[0].window_count==2 && nodes[0].window_list[0]==1 && nodes[0].window_list[1]==2);
        assert(nodes[2].window_list[0]==3 && nodes[3].window_list[0]==4);
        reset();
        /* A newly opened window can be active in a tabbed column when undo
         * restores an earlier layout without tabs. */
        nodes[2].next=NULL;
        hwm_undo_capture();
        nodes[2].next=&nodes[3];
        windows[3].strip_column=windows[0].strip_column;
        assert(hwm_workflow_set_tab(windows[0].strip_column,hwm_workflow_identity(&windows[3])));
        assert(hwm_undo_restore());
        assert(!hwm_workflow_tab(windows[0].strip_column));
        assert(hwm_redo_restore());
        assert(hwm_workflow_tab(windows[0].strip_column));
        reset();
        /* A saved tab column survives its active window closing. */
        windows[1].strip_column=1; windows[2].strip_column=1;
        assert(hwm_workflow_set_tab(1,hwm_workflow_identity(&windows[0])));
        hwm_undo_capture();
        view.root=&nodes[1]; windows[0].application=NULL;
        hwm_workflow_clear_tab(1);
        assert(hwm_undo_restore());
        HWMTabColumn *restored=hwm_workflow_tab(1);
        assert(restored && hwm_workflow_same(restored->active,hwm_workflow_identity(&windows[1])));
        assert(!hwm_workflow_tab_hidden(&windows[1]) && hwm_workflow_tab_hidden(&windows[2]));
        reset();
    }
    return 0;
}
