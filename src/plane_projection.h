#pragma once
/* Only correct a lost presentation, never an ordinary difference in
 * rounding. Tiny windows at deep zoom still have a visible centre. */
static bool hwm_projection_missing(CGRect desired,CGRect shown,CGRect screen,bool hidden)
{
    if(CGRectIsEmpty(desired) || !CGRectIntersectsRect(CGRectInset(desired,fmin(2,desired.size.width*.25),
                                                                fmin(2,desired.size.height*.25)),screen)) return false;
    // A lost transform can move a large window hundreds of points while
    // both rectangles still overlap. Require a meaningful discrepancy
    // beyond native pixel rounding, confirmed on two separate sweeps.
    return hidden || CGRectIsEmpty(shown) || !CGRectIntersectsRect(shown,desired) ||
        fabs(shown.origin.x-desired.origin.x)>4 || fabs(shown.origin.y-desired.origin.y)>4 ||
        fabs(shown.size.width-desired.size.width)>4 || fabs(shown.size.height-desired.size.height)>4;
}
