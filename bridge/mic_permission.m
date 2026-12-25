// Microphone (TCC) permission for the bridge app bundle. Without it the HAL
// silently delivers zeros from every input device.
#import <AVFoundation/AVFoundation.h>

int cm_mic_status(void) {
    switch ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]) {
    case AVAuthorizationStatusNotDetermined: return 0;
    case AVAuthorizationStatusRestricted:    return 1;
    case AVAuthorizationStatusDenied:        return 2;
    case AVAuthorizationStatusAuthorized:    return 3;
    }
    return -1;
}

void cm_mic_request(void) {
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted) { (void)granted; }];
}
