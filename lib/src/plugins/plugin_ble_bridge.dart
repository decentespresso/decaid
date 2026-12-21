const pluginBleBridgeJs = r'''
const __bindBleDriver = (driverId, factory) => {
  if (!factory || typeof factory.create !== 'function') {
    return Promise.reject(new Error('bindDriver requires create(device)'));
  }
  const factoryHandle = 'factory_' + pluginGeneration + '_' + __deviceNonce + '_' + (++__deviceSeq);
  const create = payload => {
    const metadata = payload.device;
    if (metadata.advertisement.serviceUuids) Object.freeze(metadata.advertisement.serviceUuids);
    Object.freeze(metadata.advertisement);
    Object.freeze(metadata);
    const handlers = factory.create(metadata);
    if (!handlers || typeof handlers !== 'object' || typeof handlers.then === 'function') {
      throw new Error('BLE create must return handlers synchronously, without hardware initialization');
    }
    if (typeof handlers.connect !== 'function' || typeof handlers.disconnect !== 'function') {
      throw new Error('BLE connect and disconnect handlers are required');
    }
    const handle = payload.registrationHandle;
    const sessions = new Map();
    const cleanups = new Set();
    const recoverablePublicationErrors = new WeakMap();
    const stale = () => Object.assign(new Error('BLE session retired'), {code: 'stale_session'});
    const context = (payload, cleanup) => {
      const authority = payload.gattSession;
      const callbacks = new Map();
      const record = {
        callbacks,
        disconnected: false,
        delivered: false,
        onDisconnect: null,
        callbackEpoch: 0,
        activeCallbackEpoch: 0
      };
      if (!cleanup) sessions.set(authority, record);
      else cleanups.add(record);
      const call = (operation, args = {}, callCapability) => record.disconnected
        ? Promise.reject(stale()) : __deviceCall('gatt', {
        registrationHandle: handle, authority, operation, args
      }, undefined, callCapability).then(result => result.value);
      const gatt = Object.freeze({
        discoverServices: callCapability => call('discoverServices', {}, callCapability),
        read: (service, characteristic, callCapability) =>
          call('read', {service, characteristic}, callCapability),
        writeWithResponse: (service, characteristic, data, callCapability) =>
          call('write', {service, characteristic, data, withResponse: true}, callCapability),
        writeWithoutResponse: (service, characteristic, data, callCapability) =>
          call('write', {service, characteristic, data, withResponse: false}, callCapability),
        async subscribe(service, characteristic, callback, callCapability) {
          if (typeof callback !== 'function') throw new Error('subscribe requires a callback');
          const listener = 'listener_' + (++__deviceSeq);
          callbacks.set(listener, callback);
          try {
            const result = await call(
              'subscribe',
              {service, characteristic, listener},
              callCapability,
            );
            if (result.replacedListener) callbacks.delete(result.replacedListener);
            return Object.freeze({
              async unsubscribe(unsubscribeCapability) {
                await call('unsubscribe', {subscription: result.subscription}, unsubscribeCapability);
                callbacks.delete(listener);
              }
            });
          } catch (error) {
            callbacks.delete(listener);
            throw error;
          }
        },
        onDisconnect(callback) {
          if (cleanup || typeof callback !== 'function') throw new Error('Invalid disconnect listener');
          if (record.disconnected) {
            if (!record.delivered) { record.delivered = true; callback(); }
            return;
          }
          record.onDisconnect = callback;
        }
      });
      if (cleanup) return Object.freeze({gatt});
      return Object.freeze({
        gatt,
        publish: (snapshot, sample) => record.disconnected ? Promise.reject(stale()) : __deviceCall('blePublish', {
          registrationHandle: handle, session: payload.session, snapshot, sample
        }).catch(error => {
          if (error && (typeof error === 'object' || typeof error === 'function') &&
              record.activeCallbackEpoch !== 0 &&
              sample != null && error.code === 'stale_sample') {
            recoverablePublicationErrors.set(error, {
              record,
              epoch: record.activeCallbackEpoch
            });
          }
          throw error;
        }),
        publishInfo: info => record.disconnected ? Promise.reject(stale()) : __deviceCall('blePublishInfo', {
          registrationHandle: handle, session: payload.session, info
        }).catch(error => {
          if (error && (typeof error === 'object' || typeof error === 'function') &&
              record.activeCallbackEpoch !== 0 &&
              (error.code === 'invalid_argument' || error.code === 'resource_limit')) {
            recoverablePublicationErrors.set(error, {record, epoch: record.activeCallbackEpoch});
          }
          throw error;
        }),
        reportDisconnected: () => record.disconnected ? Promise.reject(stale()) : __deviceCall('bleDisconnected', {
          registrationHandle: handle, session: payload.session
        })
      });
    };
    const boundHandlers = {...handlers};
    boundHandlers.disconnect = (payload, capability) => handlers.disconnect(context(payload, true, capability), capability);
    boundHandlers.bleEvent = async event => {
      const record = sessions.get(event.session);
      if (!record) return;
      if (event.type === 'disconnect') {
        if (record.disconnected) return;
        record.disconnected = true;
        record.callbacks.clear();
        for (const cleanup of cleanups) cleanup.disconnected = true;
        cleanups.clear();
        sessions.delete(event.session);
        const callback = record.onDisconnect;
        record.onDisconnect = null;
        if (callback) { record.delivered = true; await callback(); }
        return;
      }
      const callback = record.callbacks.get(event.listener);
      if (callback && !record.disconnected) {
        const epoch = ++record.callbackEpoch;
        record.activeCallbackEpoch = epoch;
        try {
          await callback(event.data, event.sample);
        } catch (error) {
          const provenance = error &&
            (typeof error === 'object' || typeof error === 'function')
              ? recoverablePublicationErrors.get(error) : null;
          if (!provenance || provenance.record !== record || provenance.epoch !== epoch) {
            throw error;
          }
          recoverablePublicationErrors.delete(error);
        } finally {
          if (record.activeCallbackEpoch === epoch) record.activeCallbackEpoch = 0;
        }
      }
    };
    __deviceSetHandlers(handle, {
      pluginId, generation: pluginGeneration, bridgeToken: pluginBridgeToken,
      handlers: boundHandlers,
      connectTransport: (_, payload) => context(payload, false),
      dispose: () => {
        for (const record of sessions.values()) {
          record.disconnected = true;
          record.callbacks.clear();
          record.onDisconnect = null;
        }
        for (const cleanup of cleanups) cleanup.disconnected = true;
        cleanups.clear();
        sessions.clear();
      }
    });
    return {vendor: handlers.vendor, dataChannels: handlers.dataChannels, commands: handlers.commands};
  };
  __deviceSetHandlers(factoryHandle, {
    pluginId, generation: pluginGeneration, bridgeToken: pluginBridgeToken,
    handlers: {create}
  });
  return __deviceCall('bindDriver', {registrationHandle: factoryHandle, driverId}).then(
    () => undefined,
    error => { __deviceRemoveHandlers(factoryHandle); throw error; }
  );
};
''';
