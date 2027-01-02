#ifndef SA_COMMON_H
#define SA_COMMON_H

#define SA_SOCKET_PATH_FMT "/tmp/tana2d-sa_%s.socket"
#define SA_SOCKET_BUFF_LEN 0x1000

// Tana2D owns this payload and socket independently of installed yabai helpers.
#define OSAX_VERSION                "0.5.14"
/* The oldest payload the manager still drives. Newer features are gated on
 * the attributes it reports, so an older Dock helper keeps the manager
 * running until the loader next replaces it. */
#define OSAX_COMPATIBLE_VERSION     "0.5.5"
#define OSAX_VERSION_COMPATIBLE(v)  (!strcmp((v), OSAX_VERSION) || !strcmp((v), "0.5.13") || !strcmp((v), "0.5.12") || !strcmp((v), "0.5.11") || !strcmp((v), "0.5.10") || !strcmp((v), "0.5.9") || !strcmp((v), "0.5.8") || !strcmp((v), "0.5.7") || !strcmp((v), "0.5.6") || !strcmp((v), OSAX_COMPATIBLE_VERSION))

#define OSAX_ATTRIB_DOCK_SPACES     0x01
#define OSAX_ATTRIB_DPPM            0x02
#define OSAX_ATTRIB_ADD_SPACE       0x04
#define OSAX_ATTRIB_REM_SPACE       0x08
#define OSAX_ATTRIB_MOV_SPACE       0x10
#define OSAX_ATTRIB_SET_WINDOW      0x20
#define OSAX_ATTRIB_ANIM_TIME       0x40
#define OSAX_ATTRIB_PLANE_TRANSFORM 0x80
#define OSAX_ATTRIB_INPUT_SHAPE     0x100
#define OSAX_ATTRIB_PLANE_NATIVE    0x200
#define OSAX_ATTRIB_PLANE_ALPHA     0x400
#define OSAX_ATTRIB_PLANE_DOCUMENT  0x800
#define OSAX_ATTRIB_PLANE_STREAM    0x1000
// Optional. An immediate alpha transaction cancels a worker fade in order.
#define OSAX_ATTRIB_ORDERED_FADE    0x2000

#define OSAX_ATTRIB_ALL             (OSAX_ATTRIB_DOCK_SPACES | \
                                     OSAX_ATTRIB_DPPM | \
                                     OSAX_ATTRIB_ADD_SPACE | \
                                     OSAX_ATTRIB_REM_SPACE | \
                                     OSAX_ATTRIB_MOV_SPACE | \
                                     OSAX_ATTRIB_SET_WINDOW | \
                                     OSAX_ATTRIB_ANIM_TIME | \
                                     OSAX_ATTRIB_PLANE_TRANSFORM | \
                                     OSAX_ATTRIB_INPUT_SHAPE | \
                                     OSAX_ATTRIB_PLANE_NATIVE | \
                                     OSAX_ATTRIB_PLANE_ALPHA | \
                                     OSAX_ATTRIB_PLANE_DOCUMENT | \
                                     OSAX_ATTRIB_PLANE_STREAM)

enum sa_opcode
{
    SA_OPCODE_HANDSHAKE             = 0x01,
    SA_OPCODE_SPACE_FOCUS           = 0x02,
    SA_OPCODE_SPACE_CREATE          = 0x03,
    SA_OPCODE_SPACE_DESTROY         = 0x04,
    SA_OPCODE_SPACE_MOVE            = 0x05,
    SA_OPCODE_WINDOW_MOVE           = 0x06,
    SA_OPCODE_WINDOW_OPACITY        = 0x07,
    SA_OPCODE_WINDOW_OPACITY_FADE   = 0x08,
    SA_OPCODE_WINDOW_LAYER          = 0x09,
    SA_OPCODE_WINDOW_STICKY         = 0x0A,
    SA_OPCODE_WINDOW_SHADOW         = 0x0B,
    SA_OPCODE_WINDOW_FOCUS          = 0x0C,
    SA_OPCODE_WINDOW_SCALE          = 0x0D,
    SA_OPCODE_WINDOW_SWAP_PROXY_IN  = 0x0E,
    SA_OPCODE_WINDOW_SWAP_PROXY_OUT = 0x0F,
    SA_OPCODE_WINDOW_ORDER          = 0x10,
    SA_OPCODE_WINDOW_ORDER_IN       = 0x11,
    SA_OPCODE_WINDOW_LIST_TO_SPACE  = 0x12,
    SA_OPCODE_WINDOW_TO_SPACE       = 0x13,
    SA_OPCODE_WINDOW_PLANE_TRANSFORM = 0x14,
    SA_OPCODE_WINDOW_INPUT_SHAPE     = 0x15,
    /* Keep this connection open for plane and input-shape packets, each
     * answered with one byte, instead of one connection per packet. */
    SA_OPCODE_PLANE_STREAM           = 0x16,
};

#endif
