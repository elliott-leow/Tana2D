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
        reset();
        for(int i=0;i<50;i++) { hwm_undo_capture(); windows[0].strip_width++; }
        for(int i=0;i<32;i++) assert(hwm_undo_restore());
        assert(!hwm_undo_restore() && windows[0].strip_width==418);
        for(int i=0;i<32;i++) assert(hwm_redo_restore());
        assert(!hwm_redo_restore() && windows[0].strip_width==450);
        reset();
    }
    return 0;
}
