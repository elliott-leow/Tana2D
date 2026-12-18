#include <assert.h>
#include "../src/firefox_recovery.h"

int main(void)
{
    assert(hwm_firefox_document(true, 0, false, 1686, 1047));
    assert(hwm_firefox_document(true, 0, false, 800, 600));
    assert(!hwm_firefox_document(false, 0, false, 1686, 1047));
    assert(!hwm_firefox_document(true, 3, false, 1686, 1047));
    assert(!hwm_firefox_document(true, 0, true, 1686, 1047));
    assert(!hwm_firefox_document(true, 0, false, 400, 550));
    assert(!hwm_firefox_document(true, 0, false, 560, 150));
    assert(!hwm_firefox_document(true, 0, false, NAN, 540));
    assert(!hwm_firefox_document(true, 0, false, 920, INFINITY));
}
