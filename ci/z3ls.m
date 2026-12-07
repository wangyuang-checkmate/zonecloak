// Location Services as a process of the user's session sees them: the effect, not the setting on
// disk. ci/z3.sh asks it before installing, after the helper's fix and after uninstalling: a write
// that locationd never took up reads right in the file and wrong here.
//
//   z3ls    prints 1 (on) or 0 (off)

#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>
#include <stdio.h>

int main(void) {
    @autoreleasepool {
        printf("%d\n", [CLLocationManager locationServicesEnabled] ? 1 : 0);
    }
    return 0;
}
