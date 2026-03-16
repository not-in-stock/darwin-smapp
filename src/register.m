#import <Foundation/Foundation.h>
#import <ServiceManagement/ServiceManagement.h>

static NSString *statusString(SMAppServiceStatus status) {
    switch (status) {
        case SMAppServiceStatusNotRegistered: return @"notRegistered";
        case SMAppServiceStatusEnabled: return @"enabled";
        case SMAppServiceStatusRequiresApproval: return @"requiresApproval";
        case SMAppServiceStatusNotFound: return @"notFound";
        default: return [NSString stringWithFormat:@"unknown(%ld)", (long)status];
    }
}

static void processAgents(NSString *bundlePath, BOOL unregisterMode) {
    NSString *dir = [bundlePath stringByAppendingPathComponent:
                     @"Contents/Library/LaunchAgents"];
    NSArray *items = [[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:dir error:nil];
    if (!items) return;

    for (NSString *item in items) {
        if (![item hasSuffix:@".plist"]) continue;

        SMAppService *service = [SMAppService agentServiceWithPlistName:item];

        if (unregisterMode) {
            NSError *error = nil;
            if ([service unregisterAndReturnError:&error]) {
                NSLog(@"Unregistered %@ (was %@)", item, statusString(service.status));
            } else {
                NSLog(@"Failed to unregister %@: %@", item, error.localizedDescription);
            }
            continue;
        }

        // Unregister first to pick up changes from rebuilt bundle
        if (service.status == SMAppServiceStatusEnabled) {
            [service unregisterAndReturnError:nil];
        }

        NSError *error = nil;
        if ([service registerAndReturnError:&error]) {
            NSLog(@"Registered %@ → status: %@", item, statusString(service.status));
        } else {
            NSLog(@"Failed to register %@ → status: %@, error: %@",
                  item, statusString(service.status), error.localizedDescription);
        }
    }
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        BOOL unregisterMode = NO;
        if (argc > 1 && strcmp(argv[1], "--unregister") == 0) {
            unregisterMode = YES;
        }

        processAgents(NSBundle.mainBundle.bundlePath, unregisterMode);
    }

    usleep(500000);
    return 0;
}
