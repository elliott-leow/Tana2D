#ifndef TANA_FIREFOX_RECOVERY_H
#define TANA_FIREFOX_RECOVERY_H
#include <stdbool.h>
#include <math.h>
/* Only the normal root document candidates from space_window_list qualify.
 * Firefox's Downloads panel is also level zero. Exclude short, narrow,
 * attached and elevated surfaces even if the app cannot report their role. */
static inline bool hwm_firefox_document(bool same_owner,int level,bool attached,
                                        double width,double height)
{
    return same_owner && level==0 && !attached && isfinite(width) && isfinite(height) &&
           width>=500 && height>=300 && width<=20000 && height<=20000;
}
#endif
