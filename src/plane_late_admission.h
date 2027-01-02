/* Windows the sweep asked for: they were on screen before they joined the
 * plane, so they join it where they are (hwm_place_new). */
typedef struct { uint32_t wid; pid_t pid; double time; } HWMLateAdmission;
static HWMLateAdmission hwm_adopt_late[HWM_ADOPT_LATE];
static int hwm_adopt_late_next;
static void hwm_adopt_note_late(uint32_t wid,pid_t pid,double now)
{
    if(!wid || pid<=0) return;
    HWMLateAdmission mark={wid,pid,now};
    for(int i=0;i<HWM_ADOPT_LATE;i++) if(hwm_adopt_late[i].wid==wid) { hwm_adopt_late[i]=mark; return; }
    hwm_adopt_late[hwm_adopt_late_next]=mark;
    hwm_adopt_late_next=(hwm_adopt_late_next+1)%HWM_ADOPT_LATE;
}
static bool hwm_adopt_was_late(uint32_t wid,pid_t pid,double now)
{
    for(int i=0;i<HWM_ADOPT_LATE;i++) if(wid && hwm_adopt_late[i].wid==wid) {
        HWMLateAdmission mark=hwm_adopt_late[i];
        hwm_adopt_late[i]=(HWMLateAdmission){0};
        return pid==mark.pid && now>=mark.time && now-mark.time<10;
    }
    return false;
}
