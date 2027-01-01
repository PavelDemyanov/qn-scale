#import "FakeBluetooth.h"
#import <objc/runtime.h>

// Объекты создаются мимо init: он у CoreBluetooth либо закрыт, либо лезет
// к системному Bluetooth. Освобождать их по той же причине нельзя, поэтому
// лишний retain — намеренный (файл собирается без ARC).

@implementation FakePeripheral {
    NSUUID *_fakeIdentifier;
    id<CBPeripheralDelegate> _fakeDelegate;
}
+ (instancetype)make {
    FakePeripheral *p = class_createInstance(self, 0);
    p->_fakeIdentifier = [[NSUUID UUID] retain];
    return [p retain];
}
- (NSUUID *)identifier { return _fakeIdentifier; }
- (NSString *)name { return @"QN-Scale"; }
- (id<CBPeripheralDelegate>)delegate { return _fakeDelegate; }
- (void)setDelegate:(id<CBPeripheralDelegate>)d { _fakeDelegate = d; }
- (NSArray<CBService *> *)services { return self.foundServices; }
- (void)discoverServices:(NSArray<CBUUID *> *)asked {
    if (self.onDiscoverServices) self.onDiscoverServices(asked ?: @[]);
}
- (void)discoverCharacteristics:(NSArray<CBUUID *> *)asked forService:(CBService *)service {
    if (self.onDiscoverCharacteristics) self.onDiscoverCharacteristics(service);
}
- (void)setNotifyValue:(BOOL)on forCharacteristic:(CBCharacteristic *)c {
    if (self.onNotify) self.onNotify(c);
}
- (void)writeValue:(NSData *)data forCharacteristic:(CBCharacteristic *)c type:(CBCharacteristicWriteType)type {
    if (self.onWrite) self.onWrite(data, c, type);
}
@end

@implementation FakeCentral
+ (instancetype)make { return [class_createInstance(self, 0) retain]; }
- (CBManagerState)state { return CBManagerStatePoweredOn; }
- (void)scanForPeripheralsWithServices:(NSArray<CBUUID *> *)s options:(NSDictionary<NSString *, id> *)o {
    self.scans += 1;
    self.scanning = YES;
}
- (void)stopScan { self.scanning = NO; }
- (void)connectPeripheral:(CBPeripheral *)p options:(NSDictionary<NSString *, id> *)o {
    if (self.onConnect) self.onConnect(p);
}
- (void)cancelPeripheralConnection:(CBPeripheral *)p {
    if (self.onCancel) self.onCancel(p);
}
@end
