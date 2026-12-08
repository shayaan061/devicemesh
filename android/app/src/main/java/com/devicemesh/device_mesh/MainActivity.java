package com.devicemesh.device_mesh;

import android.Manifest;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Rect;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraManager;
import android.net.Uri;
import android.os.Build;
import android.os.ParcelFileDescriptor;
import android.util.Base64;

import androidx.annotation.NonNull;

import com.google.android.gms.nearby.Nearby;
import com.google.android.gms.nearby.connection.AdvertisingOptions;
import com.google.android.gms.nearby.connection.ConnectionInfo;
import com.google.android.gms.nearby.connection.ConnectionLifecycleCallback;
import com.google.android.gms.nearby.connection.ConnectionResolution;
import com.google.android.gms.nearby.connection.ConnectionsClient;
import com.google.android.gms.nearby.connection.DiscoveredEndpointInfo;
import com.google.android.gms.nearby.connection.DiscoveryOptions;
import com.google.android.gms.nearby.connection.EndpointDiscoveryCallback;
import com.google.android.gms.nearby.connection.Payload;
import com.google.android.gms.nearby.connection.PayloadCallback;
import com.google.android.gms.nearby.connection.PayloadTransferUpdate;
import com.google.android.gms.nearby.connection.Strategy;
import com.google.android.gms.tasks.Task;
import com.google.mlkit.vision.common.InputImage;
import com.google.mlkit.vision.text.TextRecognition;
import com.google.mlkit.vision.text.TextRecognizer;
import com.google.mlkit.vision.text.latin.TextRecognizerOptions;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

public class MainActivity extends FlutterActivity {
    private static final String SERVICE = "com.devicemesh.toolbox.v2";
    private static final Strategy STRATEGY = Strategy.P2P_STAR;
    private static final int NEARBY_PERMISSION = 104;
    private static final int TORCH_PERMISSION = 105;
    private static final int EXPORT_PDF = 106;
    private static final long PACKET_LIMIT = 20L * 1024 * 1024 + 25L;

    private final Map<String, String> names = new HashMap<>();
    private final Map<TransferKey, Payload.File> incoming = new HashMap<>();
    private final Map<TransferKey, Outgoing> outgoing = new HashMap<>();
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private ConnectionsClient connections;
    private EventChannel.EventSink events;
    private MethodChannel.Result permissionResult;
    private MethodChannel.Result exportResult;
    private File exportFile;
    private TextRecognizer ocr;
    private CameraManager camera;
    private String flash;
    private boolean hostAfterPermission;
    private boolean active;
    private String pendingPeer;
    private final Set<String> connectedPeers = new HashSet<>();
    private int maxPeers = 1;

    private record TransferKey(String peer, long payload) { }

    private static final class Outgoing {
        final MethodChannel.Result result;
        final ParcelFileDescriptor descriptor;
        Outgoing(MethodChannel.Result result, ParcelFileDescriptor descriptor) {
            this.result = result;
            this.descriptor = descriptor;
        }
    }

    @Override public void configureFlutterEngine(@NonNull FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        connections = Nearby.getConnectionsClient(this);
        camera = getSystemService(CameraManager.class);
        flash = findFlash();
        ocr = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS);
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), "devicemesh/device")
                .setMethodCallHandler(this::method);
        new EventChannel(engine.getDartExecutor().getBinaryMessenger(), "devicemesh/events")
                .setStreamHandler(new EventChannel.StreamHandler() {
                    @Override public void onListen(Object arguments, EventChannel.EventSink sink) { events = sink; }
                    @Override public void onCancel(Object arguments) { events = null; }
                });
    }

    private void method(MethodCall call, MethodChannel.Result result) {
        String peer = call.argument("peer");
        try {
            switch (call.method) {
                case "host", "join" -> {
                    boolean host = call.method.equals("host");
                    Integer requested = call.argument("maxPeers");
                    maxPeers = host && requested != null ? Math.max(1, Math.min(4, requested)) : 1;
                    start(host, result);
                }
                case "connect" -> {
                    if (!active || pendingPeer != null || !connectedPeers.isEmpty() || !names.containsKey(peer)) {
                        throw new IllegalStateException("Host is unavailable");
                    }
                    pendingPeer = peer;
                    connections.stopDiscovery();
                    complete(connections.requestConnection(deviceName(), peer, lifecycle), result);
                }
                case "confirm" -> {
                    if (!Objects.equals(peer, pendingPeer) || peer == null) {
                        throw new IllegalStateException("Pairing expired");
                    }
                    if (Boolean.TRUE.equals(call.argument("accept"))) {
                        complete(connections.acceptConnection(peer, payloads), result);
                    } else {
                        complete(connections.rejectConnection(peer), result);
                    }
                }
                case "end" -> { end(); result.success(null); }
                case "send" -> {
                    requirePeer(peer);
                    byte[] data = call.argument("bytes");
                    complete(connections.sendPayload(peer, Payload.fromBytes(data)), result);
                }
                case "file" -> sendFile(peer, call.argument("path"), result);
                case "hasTorch" -> result.success(flash != null);
                case "torch" -> torch(Boolean.TRUE.equals(call.argument("on")), result);
                case "ocr" -> {
                    String path = call.argument("path");
                    InputImage image = InputImage.fromFilePath(this, Uri.fromFile(new File(path)));
                    ocr.process(image).addOnSuccessListener(text -> {
                        List<List<Object>> lines = new ArrayList<>();
                        for (var block : text.getTextBlocks()) {
                            for (var line : block.getLines()) {
                                Rect bounds = line.getBoundingBox();
                                if (bounds != null) {
                                    lines.add(Arrays.asList(line.getText(), bounds.left, bounds.top,
                                            bounds.width(), bounds.height()));
                                }
                            }
                        }
                        Map<String, Object> recognition = new HashMap<>();
                        recognition.put("text", text.getText());
                        recognition.put("lines", lines);
                        result.success(recognition);
                    })
                            .addOnFailureListener(error -> failure(result, error));
                }
                case "export" -> export(call.argument("path"), result);
                default -> result.notImplemented();
            }
        } catch (Exception error) {
            failure(result, error);
        }
    }

    private void start(boolean host, MethodChannel.Result result) {
        if (permissionResult != null) throw new IllegalStateException("Permission request in progress");
        List<String> needed = new ArrayList<>();
        if (Build.VERSION.SDK_INT >= 31) {
            needed.add(Manifest.permission.BLUETOOTH_SCAN);
            needed.add(Manifest.permission.BLUETOOTH_CONNECT);
            needed.add(Manifest.permission.BLUETOOTH_ADVERTISE);
        }
        if (Build.VERSION.SDK_INT >= 33) {
            needed.add(Manifest.permission.NEARBY_WIFI_DEVICES);
        } else {
            needed.add(Manifest.permission.ACCESS_COARSE_LOCATION);
            if (Build.VERSION.SDK_INT >= 29) needed.add(Manifest.permission.ACCESS_FINE_LOCATION);
            needed.add(Manifest.permission.READ_EXTERNAL_STORAGE);
        }
        needed.removeIf(this::granted);
        if (needed.isEmpty()) {
            open(host, result);
        } else {
            permissionResult = result;
            hostAfterPermission = host;
            requestPermissions(needed.toArray(new String[0]), NEARBY_PERMISSION);
        }
    }

    private void open(boolean host, MethodChannel.Result result) {
        active = true;
        Task<Void> task = host
                ? connections.startAdvertising(deviceName(), SERVICE, lifecycle,
                        new AdvertisingOptions.Builder().setStrategy(STRATEGY).build())
                : connections.startDiscovery(SERVICE, discovery,
                        new DiscoveryOptions.Builder().setStrategy(STRATEGY).build());
        complete(task, result);
    }

    @Override public void onRequestPermissionsResult(int code, @NonNull String[] permissions,
                                                      @NonNull int[] results) {
        super.onRequestPermissionsResult(code, permissions, results);
        if (code != TORCH_PERMISSION && code != NEARBY_PERMISSION) return;
        MethodChannel.Result result = permissionResult;
        permissionResult = null;
        if (result == null) return;
        for (String name : permissions) {
            if (!granted(name)) {
                result.error("permission", "A required permission was declined", null);
                return;
            }
        }
        if (results.length == 0) {
            result.error("permission", "Permission request cancelled", null);
            return;
        }
        try {
            if (code == NEARBY_PERMISSION) open(hostAfterPermission, result);
            else torch(true, result);
        } catch (Exception error) { failure(result, error); }
    }

    private boolean granted(String permission) {
        return checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
    }

    private void end() {
        active = false;
        pendingPeer = null;
        connectedPeers.clear();
        names.clear();
        connections.stopAdvertising();
        connections.stopDiscovery();
        connections.stopAllEndpoints();
        cancelPermission();
        clearTransfers(null);
    }

    private void cancelPermission() {
        MethodChannel.Result result = permissionResult;
        permissionResult = null;
        if (result != null) result.error("cancelled", "Session ended", null);
    }

    private void clearTransfers(String peer) {
        incoming.entrySet().removeIf(entry -> {
            if (peer != null && !peer.equals(entry.getKey().peer())) return false;
            discardReceived(entry.getValue());
            return true;
        });
        outgoing.entrySet().removeIf(entry -> {
            if (peer != null && !peer.equals(entry.getKey().peer())) return false;
            Outgoing send = entry.getValue();
            close(send.descriptor);
            send.result.error("disconnected", "The peer disconnected", null);
            return true;
        });
    }

    private void requirePeer(String peer) {
        if (peer == null || !connectedPeers.contains(peer)) {
            throw new IllegalStateException("The peer disconnected");
        }
    }

    private void sendFile(String peer, String path, MethodChannel.Result result) throws IOException {
        requirePeer(peer);
        File file = new File(path);
        if (file.length() <= 0 || file.length() > PACKET_LIMIT) throw new IOException("Invalid packet size");
        ParcelFileDescriptor fd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY);
        try {
            Payload payload = Payload.fromFile(fd);
            TransferKey key = new TransferKey(peer, payload.getId());
            outgoing.put(key, new Outgoing(result, fd));
            connections.sendPayload(peer, payload).addOnFailureListener(this, error -> {
                Outgoing interrupted = outgoing.remove(key);
                if (interrupted != null) {
                    close(interrupted.descriptor);
                    failure(interrupted.result, error);
                }
            });
        } catch (RuntimeException error) {
            close(fd);
            throw error;
        }
    }

    private void transfer(String peer, PayloadTransferUpdate update) {
        int status = update.getStatus();
        if (status == PayloadTransferUpdate.Status.IN_PROGRESS) return;
        boolean success = status == PayloadTransferUpdate.Status.SUCCESS;
        TransferKey key = new TransferKey(peer, update.getPayloadId());
        Outgoing sent = outgoing.remove(key);
        if (sent != null) {
            close(sent.descriptor);
            if (success) sent.result.success(null);
            else sent.result.error("transfer", "The image could not be sent", null);
        }
        Payload.File received = incoming.remove(key);
        if (received == null) return;
        if (success && update.getTotalBytes() <= PACKET_LIMIT) {
            io.execute(() -> copyReceived(peer, received));
        } else discardReceived(received);
    }

    private void copyReceived(String peer, Payload.File file) {
        File local = null;
        try {
            local = File.createTempFile("nearby-", ".packet", getCacheDir());
            try (InputStream in = openReceived(file); OutputStream out = new FileOutputStream(local)) {
                byte[] buffer = new byte[16_384];
                long total = 0;
                int count;
                while ((count = in.read(buffer)) != -1) {
                    total += count;
                    if (total > PACKET_LIMIT) throw new IOException("File is too large");
                    out.write(buffer, 0, count);
                }
            }
            File ready = local;
            runOnUiThread(() -> {
                if (connectedPeers.contains(peer) && events != null) {
                    emit("file", "peer", peer, "path", ready.getPath());
                } else ready.delete();
            });
        } catch (Exception error) {
            if (local != null) local.delete();
        } finally {
            discardReceived(file);
        }
    }

    private InputStream openReceived(Payload.File file) throws IOException {
        Uri uri = file.asUri();
        if (uri != null) {
            InputStream in = getContentResolver().openInputStream(uri);
            if (in != null) return in;
        }
        if (file.asJavaFile() != null) return new FileInputStream(file.asJavaFile());
        throw new IOException("No local file");
    }

    private void discardReceived(Payload.File file) {
        Uri uri = file.asUri();
        try {
            if (uri != null) getContentResolver().delete(uri, null, null);
            else if (file.asJavaFile() != null) file.asJavaFile().delete();
        } catch (RuntimeException ignored) {
            // Older Nearby versions may retain the shared copy in Downloads.
        }
    }

    private void torch(boolean on, MethodChannel.Result result) throws Exception {
        if (flash == null) throw new IllegalStateException("This device has no torch");
        if (on && !granted(Manifest.permission.CAMERA)) {
            if (permissionResult != null) throw new IllegalStateException("Permission request in progress");
            permissionResult = result;
            requestPermissions(new String[]{Manifest.permission.CAMERA}, TORCH_PERMISSION);
            return;
        }
        camera.setTorchMode(flash, on);
        result.success(null);
    }

    private String findFlash() {
        try {
            if (camera != null) for (String id : camera.getCameraIdList()) {
                if (Boolean.TRUE.equals(camera.getCameraCharacteristics(id)
                        .get(CameraCharacteristics.FLASH_INFO_AVAILABLE))) return id;
            }
        } catch (Exception ignored) {
            // Sharing stays disabled if the device has no accessible torch.
        }
        return null;
    }

    private void export(String path, MethodChannel.Result result) {
        if (exportResult != null) throw new IllegalStateException("An export is already open");
        exportFile = new File(path);
        exportResult = result;
        startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE).setType("application/pdf")
                .putExtra(Intent.EXTRA_TITLE, "DeviceMesh-scan.pdf"), EXPORT_PDF);
    }

    @Override protected void onActivityResult(int request, int resultCode, Intent data) {
        super.onActivityResult(request, resultCode, data);
        if (request != EXPORT_PDF || exportResult == null) return;
        MethodChannel.Result result = exportResult;
        File source = exportFile;
        exportResult = null;
        exportFile = null;
        if (resultCode != RESULT_OK || data == null || data.getData() == null) {
            result.error("cancelled", "Export cancelled", null);
            return;
        }
        Uri uri = data.getData();
        io.execute(() -> {
            try (InputStream in = new FileInputStream(source);
                 OutputStream out = getContentResolver().openOutputStream(uri)) {
                if (out == null) throw new IOException("No export destination");
                byte[] buffer = new byte[16_384];
                int size;
                while ((size = in.read(buffer)) != -1) out.write(buffer, 0, size);
                runOnUiThread(() -> result.success(null));
            } catch (IOException error) {
                runOnUiThread(() -> failure(result, error));
            }
        });
    }

    private final EndpointDiscoveryCallback discovery = new EndpointDiscoveryCallback() {
        @Override public void onEndpointFound(@NonNull String id, @NonNull DiscoveredEndpointInfo info) {
            runOnUiThread(() -> {
                if (!active) return;
                names.put(id, info.getEndpointName());
                emit("found", "peer", id, "name", info.getEndpointName());
            });
        }
        @Override public void onEndpointLost(@NonNull String id) {
            runOnUiThread(() -> emit("lost", "peer", id));
        }
    };

    private final ConnectionLifecycleCallback lifecycle = new ConnectionLifecycleCallback() {
        @Override public void onConnectionInitiated(@NonNull String id, @NonNull ConnectionInfo info) {
            runOnUiThread(() -> {
                if (!active || connectedPeers.contains(id) || connectedPeers.size() >= maxPeers
                        || (pendingPeer != null && !id.equals(pendingPeer))) {
                    connections.rejectConnection(id);
                    return;
                }
                pendingPeer = id;
                byte[] token = info.getRawAuthenticationToken();
                if (token == null || token.length < 4) {
                    connections.rejectConnection(id);
                    return;
                }
                // Nearby Swift displays the first five characters of the uppercase URL-safe
                // Base64 handshake token. Use that same display format for every Android peer.
                String code = Base64.encodeToString(token,
                        Base64.URL_SAFE | Base64.NO_PADDING | Base64.NO_WRAP)
                        .substring(0, 5)
                        .toUpperCase(Locale.ROOT);
                names.put(id, info.getEndpointName());
                emit("pair", "peer", id, "code", code, "name", info.getEndpointName());
            });
        }
        @Override public void onConnectionResult(@NonNull String id, @NonNull ConnectionResolution outcome) {
            runOnUiThread(() -> {
                if (!id.equals(pendingPeer)) return;
                pendingPeer = null;
                if (outcome.getStatus().isSuccess()) {
                    connectedPeers.add(id);
                    emit("connected", "peer", id, "name", names.get(id));
                } else emit("rejected", "peer", id);
            });
        }
        @Override public void onDisconnected(@NonNull String id) {
            runOnUiThread(() -> {
                if (connectedPeers.remove(id)) {
                    names.remove(id);
                    emit("disconnected", "peer", id);
                    clearTransfers(id);
                } else if (id.equals(pendingPeer)) {
                    pendingPeer = null;
                    emit("rejected", "peer", id);
                }
            });
        }
    };

    private final PayloadCallback payloads = new PayloadCallback() {
        @Override public void onPayloadReceived(@NonNull String id, @NonNull Payload payload) {
            runOnUiThread(() -> {
                if (!connectedPeers.contains(id)) return;
                if (payload.getType() == Payload.Type.FILE && payload.asFile() != null) {
                    incoming.put(new TransferKey(id, payload.getId()), payload.asFile());
                } else if (payload.getType() == Payload.Type.BYTES) {
                    emit("data", "peer", id, "bytes", payload.asBytes());
                }
            });
        }
        @Override public void onPayloadTransferUpdate(@NonNull String id, @NonNull PayloadTransferUpdate update) {
            runOnUiThread(() -> transfer(id, update));
        }
    };

    private void emit(String type, Object... values) {
        if (events == null) return;
        Map<String, Object> message = new HashMap<>();
        message.put("type", type);
        for (int i = 0; i < values.length; i += 2) message.put((String) values[i], values[i + 1]);
        events.success(message);
    }

    private void complete(Task<Void> task, MethodChannel.Result result) {
        task.addOnSuccessListener(this, ignored -> result.success(null))
                .addOnFailureListener(this, error -> failure(result, error));
    }

    private static void failure(MethodChannel.Result result, Exception error) {
        result.error("device", error.getMessage(), null);
    }

    private static void close(ParcelFileDescriptor descriptor) {
        try { descriptor.close(); } catch (IOException ignored) { }
    }

    private static String deviceName() { return "DeviceMesh · " + Build.MODEL; }

    @Override protected void onDestroy() {
        if (connections != null) end();
        if (ocr != null) ocr.close();
        io.shutdown();
        super.onDestroy();
    }
}
