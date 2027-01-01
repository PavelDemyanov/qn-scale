#import <CoreBluetooth/CoreBluetooth.h>

NS_ASSUME_NONNULL_BEGIN

/// Весы, которыми управляет проверка: что ответить, решают блоки.
@interface FakePeripheral : CBPeripheral
+ (instancetype)make NS_RETURNS_RETAINED;
@property (copy, nullable) void (^onDiscoverServices)(NSArray<CBUUID *> *asked);
@property (copy, nullable) void (^onDiscoverCharacteristics)(CBService *service);
@property (copy, nullable) void (^onNotify)(CBCharacteristic *characteristic);
@property (copy, nullable) void (^onWrite)(NSData *data, CBCharacteristic *characteristic, CBCharacteristicWriteType type);
@property (copy, nullable) NSArray<CBService *> *foundServices;
@end

@interface FakeCentral : CBCentralManager
+ (instancetype)make NS_RETURNS_RETAINED;
@property NSInteger scans;
@property BOOL scanning;
@property (copy, nullable) void (^onConnect)(CBPeripheral *peripheral);
@property (copy, nullable) void (^onCancel)(CBPeripheral *peripheral);
@end

NS_ASSUME_NONNULL_END
