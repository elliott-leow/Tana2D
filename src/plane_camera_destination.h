#pragma once
#include "plane_geometry.h"

/* A saved camera must describe a single instant. During a transition the
 * view already holds the final offsets, while the current scale is still
 * changing. Use the complete destination for both save and undo. */
static inline HWMPlaneCamera hwm_camera_destination(struct view *view)
{
    if(hwm_camera_animating) return hwm_camera_target;
    return (HWMPlaneCamera){view->strip_target_offset,hwm_plane_y_target,hwm_plane_scale};
}
