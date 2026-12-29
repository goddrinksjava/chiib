package org.chiib;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.SocketTimeoutException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.SecureRandom;
import java.security.cert.Certificate;
import java.security.cert.CertificateException;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.security.spec.PKCS8EncodedKeySpec;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collection;
import java.util.Collections;
import java.util.List;
import javax.net.ssl.KeyManagerFactory;
import javax.net.ssl.SNIHostName;
import javax.net.ssl.SSLContext;
import javax.net.ssl.SSLParameters;
import javax.net.ssl.SSLSocket;
import javax.net.ssl.SSLSocketFactory;
import javax.net.ssl.TrustManager;
import javax.net.ssl.TrustManagerFactory;
import javax.net.ssl.X509TrustManager;

// Android TLS transport helper for chiib:http. Uses the platform's
// Conscrypt-backed SSLSocket and system trust store. Supports custom root CA
// PEM/file, disable_system_roots, mTLS client cert/key (PEM, PKCS#8 or RSA
// PKCS#1 private key), TLS 1.2+ and HTTPS endpoint identification.
public final class ChiibTls {
    public static final class Conn {
        private final SSLSocket socket;
        private final InputStream in;
        private final OutputStream out;
        private final Object readLock = new Object();
        private final Object writeLock = new Object();

        private Conn(SSLSocket socket) throws IOException {
            this.socket = socket;
            this.in = socket.getInputStream();
            this.out = socket.getOutputStream();
        }

        public int read(byte[] buf, int off, int len) throws IOException {
            synchronized (readLock) {
                return in.read(buf, off, len);
            }
        }

        public void write(byte[] buf, int off, int len) throws IOException {
            synchronized (writeLock) {
                out.write(buf, off, len);
                out.flush();
            }
        }

        public void close() {
            try {
                socket.close();
            } catch (IOException ignored) {
            }
        }
    }

    public static Conn open(String host, int port, int timeoutMs, boolean insecure,
            boolean disableSystemRoots, String caFile, byte[] caPem,
            String certFile, String keyFile) throws Exception {
        if (host == null || host.isEmpty() || port <= 0 || port > 65535) {
            throw new IOException("invalid host/port");
        }
        TrustManager[] trustManagers = buildTrustManagers(insecure, disableSystemRoots, caFile, caPem);
        KeyManagerFactory kmf = null;
        if (certFile != null && !certFile.isEmpty() && keyFile != null && !keyFile.isEmpty()) {
            kmf = buildKeyManagerFactory(certFile, keyFile);
        }
        SSLContext context = SSLContext.getInstance("TLS");
        context.init(kmf == null ? null : kmf.getKeyManagers(), trustManagers, new SecureRandom());
        SSLSocketFactory factory = context.getSocketFactory();
        SSLSocket socket = (SSLSocket) factory.createSocket();
        int timeout = timeoutMs > 0 ? timeoutMs : 0;
        socket.setSoTimeout(timeout);
        SSLParameters params = socket.getSSLParameters();
        if (!insecure) {
            params.setEndpointIdentificationAlgorithm("HTTPS");
        }
        try {
            params.setServerNames(Collections.singletonList(new SNIHostName(host)));
        } catch (IllegalArgumentException ignored) {
            // IP literals and invalid SNI names use the host for verification only.
        }
        socket.setSSLParameters(params);
        List<String> protocols = new ArrayList<>();
        for (String p : socket.getSupportedProtocols()) {
            if ("TLSv1.3".equals(p) || "TLSv1.2".equals(p)) {
                protocols.add(p);
            }
        }
        if (!protocols.isEmpty()) {
            socket.setEnabledProtocols(protocols.toArray(new String[0]));
        }
        socket.connect(new InetSocketAddress(host, port), timeout);
        socket.setTcpNoDelay(true);
        socket.startHandshake();
        return new Conn(socket);
    }

    private static TrustManager[] buildTrustManagers(boolean insecure,
            boolean disableSystemRoots, String caFile, byte[] caPem) throws Exception {
        if (insecure) {
            return new TrustManager[] {new TrustAllManager()};
        }
        boolean hasCustom = (caFile != null && !caFile.isEmpty()) || (caPem != null && caPem.length > 0);
        if (!hasCustom && !disableSystemRoots) {
            return null; // SSLContext default system trust store
        }
        X509TrustManager custom = null;
        if (hasCustom) {
            KeyStore ks = KeyStore.getInstance(KeyStore.getDefaultType());
            ks.load(null, null);
            CertificateFactory cf = CertificateFactory.getInstance("X.509");
            int idx = 0;
            if (caFile != null && !caFile.isEmpty()) {
                byte[] bytes = Files.readAllBytes(Paths.get(caFile));
                for (Certificate c : cf.generateCertificates(new ByteArrayInputStream(bytes))) {
                    ks.setCertificateEntry("ca-file-" + (idx++), c);
                }
            }
            if (caPem != null && caPem.length > 0) {
                for (Certificate c : cf.generateCertificates(new ByteArrayInputStream(caPem))) {
                    ks.setCertificateEntry("ca-pem-" + (idx++), c);
                }
            }
            custom = trustManagerFromStore(ks);
        }
        if (disableSystemRoots) {
            if (custom != null) {
                return new TrustManager[] {custom};
            }
            KeyStore empty = KeyStore.getInstance(KeyStore.getDefaultType());
            empty.load(null, null);
            return new TrustManager[] {trustManagerFromStore(empty)};
        }
        TrustManagerFactory tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
        tmf.init((KeyStore) null);
        X509TrustManager system = findX509(tmf.getTrustManagers());
        return new TrustManager[] {new CompositeTrustManager(custom, system)};
    }

    private static X509TrustManager trustManagerFromStore(KeyStore ks) throws Exception {
        TrustManagerFactory tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
        tmf.init(ks);
        X509TrustManager tm = findX509(tmf.getTrustManagers());
        if (tm == null) {
            throw new GeneralSecurityException("no X509TrustManager available");
        }
        return tm;
    }

    private static X509TrustManager findX509(TrustManager[] managers) {
        if (managers == null) {
            return null;
        }
        for (TrustManager tm : managers) {
            if (tm instanceof X509TrustManager) {
                return (X509TrustManager) tm;
            }
        }
        return null;
    }

    private static KeyManagerFactory buildKeyManagerFactory(String certFile, String keyFile) throws Exception {
        byte[] certBytes = Files.readAllBytes(Paths.get(certFile));
        byte[] keyBytes = Files.readAllBytes(Paths.get(keyFile));
        CertificateFactory cf = CertificateFactory.getInstance("X.509");
        Collection<? extends Certificate> certs = cf.generateCertificates(new ByteArrayInputStream(certBytes));
        if (certs.isEmpty()) {
            throw new GeneralSecurityException("client certificate PEM is empty");
        }
        X509Certificate[] chain = certs.toArray(new X509Certificate[0]);
        PrivateKey key = parsePrivateKey(keyBytes);
        KeyStore ks = KeyStore.getInstance(KeyStore.getDefaultType());
        ks.load(null, null);
        ks.setKeyEntry("client", key, new char[0], chain);
        KeyManagerFactory kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
        kmf.init(ks, new char[0]);
        return kmf;
    }

    private static PrivateKey parsePrivateKey(byte[] pem) throws Exception {
        byte[] der = findPemBlock(pem, "PRIVATE KEY");
        if (der != null) {
            PKCS8EncodedKeySpec spec = new PKCS8EncodedKeySpec(der);
            try {
                return KeyFactory.getInstance("RSA").generatePrivate(spec);
            } catch (GeneralSecurityException ignored) {
                return KeyFactory.getInstance("EC").generatePrivate(spec);
            }
        }
        byte[] rsa = findPemBlock(pem, "RSA PRIVATE KEY");
        if (rsa != null) {
            byte[] wrapped = wrapRsaPkcs1InPkcs8(rsa);
            return KeyFactory.getInstance("RSA").generatePrivate(new PKCS8EncodedKeySpec(wrapped));
        }
        throw new GeneralSecurityException("unsupported private key PEM (use PKCS#8 or RSA PKCS#1)");
    }

    private static byte[] findPemBlock(byte[] data, String label) {
        String text = new String(data, StandardCharsets.US_ASCII);
        String begin = "-----BEGIN " + label + "-----";
        String end = "-----END " + label + "-----";
        int i = text.indexOf(begin);
        if (i < 0) {
            return null;
        }
        int j = text.indexOf(end, i + begin.length());
        if (j < 0) {
            return null;
        }
        String body = text.substring(i + begin.length(), j).replaceAll("\\s", "");
        return Base64.getDecoder().decode(body);
    }

    private static byte[] wrapRsaPkcs1InPkcs8(byte[] pkcs1) throws IOException {
        // AlgorithmIdentifier: rsaEncryption OID 1.2.840.113549.1.1.1 + NULL
        byte[] algId = new byte[] {
            0x30, 0x0d, 0x06, 0x09, 0x2a, (byte) 0x86, 0x48, (byte) 0x86,
            (byte) 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00
        };
        ByteArrayOutputStream content = new ByteArrayOutputStream();
        content.write(new byte[] {0x02, 0x01, 0x00}); // version 0
        content.write(algId);
        content.write(0x04); // OCTET STRING
        writeDerLength(content, pkcs1.length);
        content.write(pkcs1);
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        out.write(0x30);
        writeDerLength(out, content.size());
        content.writeTo(out);
        return out.toByteArray();
    }

    private static void writeDerLength(ByteArrayOutputStream out, int len) {
        if (len < 0x80) {
            out.write(len);
        } else if (len < 0x100) {
            out.write(0x81);
            out.write(len);
        } else if (len < 0x10000) {
            out.write(0x82);
            out.write((len >> 8) & 0xff);
            out.write(len & 0xff);
        } else {
            out.write(0x84);
            out.write((len >> 24) & 0xff);
            out.write((len >> 16) & 0xff);
            out.write((len >> 8) & 0xff);
            out.write(len & 0xff);
        }
    }

    private static final class TrustAllManager implements X509TrustManager {
        @Override
        public void checkClientTrusted(X509Certificate[] chain, String authType) {
        }

        @Override
        public void checkServerTrusted(X509Certificate[] chain, String authType) {
        }

        @Override
        public X509Certificate[] getAcceptedIssuers() {
            return new X509Certificate[0];
        }
    }

    private static final class CompositeTrustManager implements X509TrustManager {
        private final X509TrustManager primary;
        private final X509TrustManager fallback;

        CompositeTrustManager(X509TrustManager primary, X509TrustManager fallback) {
            this.primary = primary;
            this.fallback = fallback;
        }

        @Override
        public void checkClientTrusted(X509Certificate[] chain, String authType) throws CertificateException {
            try {
                primary.checkClientTrusted(chain, authType);
            } catch (CertificateException first) {
                fallback.checkClientTrusted(chain, authType);
            }
        }

        @Override
        public void checkServerTrusted(X509Certificate[] chain, String authType) throws CertificateException {
            try {
                primary.checkServerTrusted(chain, authType);
            } catch (CertificateException first) {
                fallback.checkServerTrusted(chain, authType);
            }
        }

        @Override
        public X509Certificate[] getAcceptedIssuers() {
            X509Certificate[] a = primary.getAcceptedIssuers();
            X509Certificate[] b = fallback.getAcceptedIssuers();
            X509Certificate[] out = Arrays.copyOf(a, a.length + b.length);
            System.arraycopy(b, 0, out, a.length, b.length);
            return out;
        }
    }
}
