package com.bwgjoseph.observability.starter.debezium;

import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import javax.management.InstanceAlreadyExistsException;
import javax.management.MBeanRegistrationException;
import javax.management.MBeanServer;
import javax.management.MBeanServerFactory;
import javax.management.MalformedObjectNameException;
import javax.management.NotCompliantMBeanException;
import javax.management.ObjectName;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

import static org.assertj.core.api.Assertions.assertThat;

class DebeziumMetricsBinderTest {

    public interface TestConnectorMBean {
        long getTotalNumberOfEvents();
    }

    public static class TestConnector implements TestConnectorMBean {
        private final long value;

        TestConnector(long value) {
            this.value = value;
        }

        @Override
        public long getTotalNumberOfEvents() {
            return value;
        }
    }

    private MBeanServer mBeanServer;

    @BeforeEach
    void createIsolatedMBeanServer() {
        // A fresh MBeanServer per test avoids leaking MBeans/listeners across tests -
        // the platform MBeanServer is process-wide shared state.
        this.mBeanServer = MBeanServerFactory.createMBeanServer();
    }

    @AfterEach
    void releaseMBeanServer() {
        MBeanServerFactory.releaseMBeanServer(this.mBeanServer);
    }

    private void register(String objectName, long value) throws MalformedObjectNameException,
            InstanceAlreadyExistsException, MBeanRegistrationException, NotCompliantMBeanException {
        mBeanServer.registerMBean(new TestConnector(value), new ObjectName(objectName));
    }

    @Test
    void initialScanPicksUpKafkaConnectMBeansRegisteredBeforeBindTo() throws Exception {
        // Regression guard: the initial scan used to only query "debezium.*:*", silently
        // missing any kafka.connect MBeans already registered before this binder started.
        register("kafka.connect.test:type=connector,context=ctx1", 7);

        DebeziumMetricsBinder binder = new DebeziumMetricsBinder(mBeanServer, "debezium");
        SimpleMeterRegistry registry = new SimpleMeterRegistry();
        binder.bindTo(registry);

        assertThat(registry.get("debezium.total.number.of.events")
                .tag("context", "ctx1")
                .functionCounter()
                .count()).isEqualTo(7.0);

        binder.shutdown();
    }

    @Test
    void differentKeyPropertiesDoNotCollideOnTheSameMeter() throws Exception {
        // Regression guard: only tagging by "context" meant two MBeans sharing the same
        // context but differing in another key property (task) collided on one meter id,
        // silently dropping all but the first-registered instance's data.
        register("debezium.test:type=connector,context=ctx1,task=task1", 10);
        register("debezium.test:type=connector,context=ctx1,task=task2", 20);

        DebeziumMetricsBinder binder = new DebeziumMetricsBinder(mBeanServer, "debezium");
        SimpleMeterRegistry registry = new SimpleMeterRegistry();
        binder.bindTo(registry);

        assertThat(registry.get("debezium.total.number.of.events")
                .tag("task", "task1")
                .functionCounter()
                .count()).isEqualTo(10.0);
        assertThat(registry.get("debezium.total.number.of.events")
                .tag("task", "task2")
                .functionCounter()
                .count()).isEqualTo(20.0);

        binder.shutdown();
    }

    @Test
    void shutdownRemovesTheJmxListenerSoLaterMBeansAreNoLongerPickedUp() throws Exception {
        DebeziumMetricsBinder binder = new DebeziumMetricsBinder(mBeanServer, "debezium");
        SimpleMeterRegistry registry = new SimpleMeterRegistry();
        binder.bindTo(registry);

        binder.shutdown();

        // Registered only after shutdown() - the (now-removed) listener must not pick this up.
        register("debezium.test:type=connector,context=ctx2", 99);

        assertThat(registry.find("debezium.total.number.of.events").functionCounters()).isEmpty();
    }

    @Test
    void concurrentMBeanRegistrationsDoNotCorruptRegisteredMetersTracking() throws Exception {
        // Regression guard: registeredMeters used to be a plain HashSet, read/written from
        // both the calling thread and the JMX notification-dispatch thread with no
        // synchronization - this drives concurrent mutation to flush out that bug.
        DebeziumMetricsBinder binder = new DebeziumMetricsBinder(mBeanServer, "debezium");
        SimpleMeterRegistry registry = new SimpleMeterRegistry();
        binder.bindTo(registry);

        int threadCount = 16;
        ExecutorService pool = Executors.newFixedThreadPool(threadCount);
        CountDownLatch ready = new CountDownLatch(threadCount);
        CountDownLatch go = new CountDownLatch(1);
        try {
            for (int i = 0; i < threadCount; i++) {
                int idx = i;
                pool.submit(() -> {
                    ready.countDown();
                    try {
                        go.await();
                        register("debezium.test:type=connector,context=ctx-" + idx, idx);
                    } catch (Exception e) {
                        throw new RuntimeException(e);
                    }
                });
            }
            ready.await();
            go.countDown();
        } finally {
            pool.shutdown();
            assertThat(pool.awaitTermination(10, TimeUnit.SECONDS)).isTrue();
        }

        // Give the async JMX notification dispatch thread a moment to deliver all events.
        await(() -> registry.find("debezium.total.number.of.events").functionCounters().size() == threadCount);

        binder.shutdown();
    }

    private void await(java.util.function.BooleanSupplier condition) throws InterruptedException {
        long deadline = System.currentTimeMillis() + 5000;
        while (System.currentTimeMillis() < deadline) {
            if (condition.getAsBoolean()) {
                return;
            }
            Thread.sleep(50);
        }
        assertThat(condition.getAsBoolean()).isTrue();
    }
}
