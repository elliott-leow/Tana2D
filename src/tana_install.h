#pragma once
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <sys/stat.h>
#include <errno.h>

/* Stage on the destination volume. The old bundle remains in place until
 * the signed copy is complete, then stays available until launch succeeds. */
static NSString *tana_install_identity(NSString *path)
{
    struct stat st;
    if(lstat(path.fileSystemRepresentation,&st)) return nil;
    if(!S_ISDIR(st.st_mode)) { errno=ENOTDIR; return nil; }
    return [NSString stringWithFormat:@"%llu:%llu",(unsigned long long)st.st_dev,(unsigned long long)st.st_ino];
}

static BOOL tana_install_is_manager(NSString *path)
{
    NSString *info=[path stringByAppendingPathComponent:@"Contents/Info.plist"];
    NSDictionary *plist=[NSDictionary dictionaryWithContentsOfURL:[NSURL fileURLWithPath:info] error:NULL];
    return [plist[@"CFBundleIdentifier"] isEqual:@"dev.tana2d.manager"];
}

static NSDictionary *tana_install_stage(NSFileManager *fm,NSString *source,NSString *destination,
                                       BOOL (^verify)(NSString *),BOOL (^running)(NSString *),NSString **problem)
{
    NSString *parent=destination.stringByDeletingLastPathComponent;
    if(![fm createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:NULL]) {
        *problem=@"The Applications folder is unavailable. Check its permissions and try again."; return nil;
    }
    NSString *old=tana_install_identity(destination);
    if((!old && errno!=ENOENT) || (old && (!tana_install_is_manager(destination) ||
        [old isEqual:tana_install_identity(source)]))) {
        *problem=[NSString stringWithFormat:@"Another item is already at %@. It was left in place.",destination]; return nil;
    }
    if(old && running(destination)) {
        *problem=@"Quit the installed copy of Tana2D before replacing it."; return nil;
    }
    NSString *folder=[parent stringByAppendingPathComponent:[@".Tana2D.install." stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSString *stage=[folder stringByAppendingPathComponent:@"Tana2D.app"];
    if(![fm createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:NULL]) {
        *problem=@"Cannot write to the Applications folder. Check its permissions and try again."; return nil;
    }
    if(![fm copyItemAtPath:source toPath:stage error:NULL] || !tana_install_is_manager(stage) || !verify(stage)) {
        [fm removeItemAtPath:folder error:NULL];
        *problem=@"Could not copy and verify Tana2D. Check that you have a complete download and enough disk space."; return nil;
    }
    NSString *installed=tana_install_identity(stage);
    if(!installed || (old && (![old isEqual:tana_install_identity(destination)] || running(destination))) ||
       renamex_np(stage.fileSystemRepresentation,destination.fileSystemRepresentation,old ? RENAME_SWAP : RENAME_EXCL)) {
        [fm removeItemAtPath:folder error:NULL];
        *problem=@"The destination changed or cannot be replaced. Check Applications and try again."; return nil;
    }
    return @{@"stage":stage,@"destination":destination,@"installed":installed,@"previous":old ?: @""};
}

/* Only undo our own exchange. Leave both copies intact if another update
 * has since taken over, or if the original cannot safely be put back. */
static NSString *tana_install_finish(NSFileManager *fm,NSDictionary *plan,BOOL launched)
{
    NSString *stage=plan[@"stage"], *destination=plan[@"destination"], *previous=plan[@"previous"];
    if(previous.length) {
        if(![previous isEqual:tana_install_identity(stage)] ||
           ![plan[@"installed"] isEqual:tana_install_identity(destination)])
            return [NSString stringWithFormat:@"Applications changed during setup. Check the previous copy at %@.",stage];
        if(!launched) {
            if(renamex_np(stage.fileSystemRepresentation,destination.fileSystemRepresentation,RENAME_SWAP))
                return [NSString stringWithFormat:@"The new copy did not open. The previous copy is at %@.",stage];
        } else if(![fm trashItemAtURL:[NSURL fileURLWithPath:stage] resultingItemURL:NULL error:NULL]) {
            return [NSString stringWithFormat:@"Tana2D opened. The previous copy was kept at %@.",stage];
        }
    }
    [fm removeItemAtPath:stage.stringByDeletingLastPathComponent error:NULL];
    if(launched) return nil;
    return previous.length ? @"The new copy did not open. Your previous Tana2D was restored in Applications." :
        @"Tana2D was copied to Applications. Open it there to finish setup.";
}
