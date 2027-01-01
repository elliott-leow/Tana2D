#import <Foundation/Foundation.h>
#include <assert.h>
#include "../src/tana_install.h"

// Keep the entire transaction inside the test directory, including Trash.
@interface TestInstallManager : NSFileManager
@property(nonatomic,copy) NSString *trash;
@property(nonatomic) BOOL preventTrash;
@end
@implementation TestInstallManager
- (BOOL)trashItemAtURL:(NSURL *)url resultingItemURL:(NSURL **)outURL error:(NSError **)error
{
    (void)outURL;
    return !self.preventTrash && [self moveItemAtPath:url.path toPath:self.trash error:error];
}
@end
static void makeBundle(NSFileManager *fm,NSString *app,NSString *identifier)
{
    NSString *contents=[app stringByAppendingPathComponent:@"Contents"];
    assert([fm createDirectoryAtPath:contents withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSDictionary *info=@{@"CFBundleIdentifier":identifier};
    assert([info writeToURL:[NSURL fileURLWithPath:[contents stringByAppendingPathComponent:@"Info.plist"]] error:NULL]);
}
int main(int argc, const char *argv[])
{
    @autoreleasepool {
        TestInstallManager *fm=[[[TestInstallManager alloc] init] autorelease];
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        fm.trash=[dir stringByAppendingPathComponent:@"Trash"];
        NSString *source=[dir stringByAppendingPathComponent:@"Download/Tana2D.app"];
        NSString *dest=[dir stringByAppendingPathComponent:@"Applications copy/Tana2D.app"];
        NSString *identifier=@"dev.tana2d.manager";
        if(argc>1) {
            assert([fm createDirectoryAtPath:source.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL]);
            assert([fm copyItemAtPath:@(argv[1]) toPath:source error:NULL]);
        } else makeBundle(fm,source,identifier);
        __block BOOL trusted=YES,running=NO;
        __block int verifyCount=0;
        BOOL (^verify)(NSString *)=^BOOL(NSString *app) {
            ++verifyCount;
            if(!trusted || argc<2) return trusted;
            NSTask *task=[[[NSTask alloc] init] autorelease];
            task.launchPath=@"/usr/bin/codesign"; task.arguments=@[@"--verify",@"--deep",@"--strict",@"--all-architectures",app];
            assert([task launchAndReturnError:NULL]); [task waitUntilExit]; return task.terminationStatus==0;
        };
        BOOL (^active)(NSString *)=^BOOL(NSString *app){assert([app isEqual:dest]);return running;};
        NSString *problem=nil;
        // The first install survives a failed launch for manual recovery.
        NSDictionary *plan=tana_install_stage(fm,source,dest,verify,active,&problem);
        assert(plan && !problem && verifyCount==1);
        assert(tana_install_finish(fm,plan,NO) && tana_install_is_manager(dest));
        NSString *previous=tana_install_identity(dest);
        running=YES;
        assert(!tana_install_stage(fm,source,dest,verify,active,&problem) && problem && verifyCount==1);
        running=NO; trusted=NO;
        assert(!tana_install_stage(fm,source,dest,verify,active,&problem) && verifyCount==2);
        assert([tana_install_identity(dest) isEqual:previous]);
        trusted=YES;
        plan=tana_install_stage(fm,source,dest,verify,active,&problem);
        assert(plan && [tana_install_identity(plan[@"stage"]) isEqual:previous]);
        assert([tana_install_finish(fm,plan,NO) containsString:@"restored"]);
        assert([tana_install_identity(dest) isEqual:previous]);
        plan=tana_install_stage(fm,source,dest,verify,active,&problem);
        assert(plan && !tana_install_finish(fm,plan,YES));
        assert([tana_install_identity(fm.trash) isEqual:previous] && [tana_install_identity(dest) isEqual:plan[@"installed"]]);
        assert([fm contentsOfDirectoryAtPath:dest.stringByDeletingLastPathComponent error:NULL].count==1);
        fm.preventTrash=YES;
        plan=tana_install_stage(fm,source,dest,verify,active,&problem);
        assert(plan && [tana_install_finish(fm,plan,YES) containsString:plan[@"stage"]]);
        assert([tana_install_identity(dest) isEqual:plan[@"installed"]]);
        assert([tana_install_identity(plan[@"stage"]) isEqual:plan[@"previous"]]);
        // Interleaved replacements cannot roll back someone else's work.
        plan=tana_install_stage(fm,source,dest,verify,active,&problem);
        assert(plan);
        NSString *second=[dir stringByAppendingPathComponent:@"Moved.app"];
        assert([fm moveItemAtPath:dest toPath:second error:NULL]);
        makeBundle(fm,dest,@"example.other");
        NSString *other=tana_install_identity(dest);
        assert(tana_install_finish(fm,plan,NO) && [tana_install_identity(plan[@"stage"]) isEqual:plan[@"previous"]]);
        assert(!tana_install_stage(fm,source,dest,verify,active,&problem));
        assert([tana_install_identity(dest) isEqual:other]);
        assert([fm removeItemAtPath:dest error:NULL]);
        assert([fm createSymbolicLinkAtPath:dest withDestinationPath:source error:NULL]);
        assert(!tana_install_stage(fm,source,dest,verify,active,&problem));
        assert([fm removeItemAtPath:dest error:NULL]);
        assert([fm createSymbolicLinkAtPath:dest withDestinationPath:@"missing" error:NULL]);
        assert(!tana_install_stage(fm,source,dest,verify,active,&problem));
        assert([fm removeItemAtPath:dest error:NULL]);
        assert(!tana_install_stage(fm,source,source,verify,active,&problem));
        assert(!tana_install_stage(fm,@"missing",dest,verify,active,&problem));
        assert(![fm fileExistsAtPath:dest] && tana_install_is_manager(source));
        assert([fm removeItemAtPath:dir error:NULL]);
        puts("Setup installation checks passed for staging, exchange, launch rollback and intervening updates.");
    }
}
