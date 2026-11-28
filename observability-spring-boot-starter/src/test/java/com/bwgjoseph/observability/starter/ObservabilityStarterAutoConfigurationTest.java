package com.bwgjoseph.observability.starter;

import com.bwgjoseph.observability.starter.core.ActuatorNoiseObservationPredicate;
import com.bwgjoseph.observability.starter.core.LgtmCoreAutoConfiguration;
import com.bwgjoseph.observability.starter.debezium.DebeziumMetricsBinder;
import com.bwgjoseph.observability.starter.debezium.LgtmDebeziumAutoConfiguration;
import com.bwgjoseph.observability.starter.metrics.LgtmMetricsAutoConfiguration;
import com.bwgjoseph.observability.starter.security.LgtmSecurityAutoConfiguration;
import com.bwgjoseph.observability.starter.security.SecurityObservationHandler;
import io.debezium.embedded.Connect;
import io.micrometer.core.instrument.config.MeterFilter;
import io.micrometer.observation.ObservationPredicate;
import io.micrometer.tracing.Tracer;
import org.junit.jupiter.api.Test;
import org.springframework.boot.autoconfigure.AutoConfigurations;
import org.springframework.boot.test.context.FilteredClassLoader;
import org.springframework.boot.test.context.runner.ApplicationContextRunner;
import org.springframework.security.core.context.SecurityContextHolder;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.Mockito.mock;

class ObservabilityStarterAutoConfigurationTest {

    private final ApplicationContextRunner contextRunner = new ApplicationContextRunner()
            .withConfiguration(AutoConfigurations.of(
                    LgtmCoreAutoConfiguration.class,
                    LgtmSecurityAutoConfiguration.class,
                    LgtmMetricsAutoConfiguration.class,
                    LgtmDebeziumAutoConfiguration.class
            ));

    @Test
    void coreBeansAreLoadedByDefault() {
        contextRunner.run(context -> {
            assertThat(context).hasSingleBean(LgtmObservabilityProperties.class);
            assertThat(context).hasSingleBean(ObservationPredicate.class);
            assertThat(context).hasBean("lgtmActuatorNoiseObservationPredicate");
        });
    }

    @Test
    void coreBeansBackOffWhenDisabled() {
        contextRunner
                .withPropertyValues("lgtm.observability.enabled=false")
                .run(context -> {
                    assertThat(context).doesNotHaveBean(ObservationPredicate.class);
                });
    }

    @Test
    void securityBeansLoadWhenClassAndTracerPresent() {
        contextRunner
                .withBean(Tracer.class, () -> mock(Tracer.class))
                .run(context -> {
                    assertThat(context).hasSingleBean(SecurityObservationHandler.class);
                });
    }

    @Test
    void securityBeansBackOffWhenSecurityContextHolderAbsent() {
        contextRunner
                .withClassLoader(new FilteredClassLoader(SecurityContextHolder.class))
                .withBean(Tracer.class, () -> mock(Tracer.class))
                .run(context -> {
                    assertThat(context).doesNotHaveBean(SecurityObservationHandler.class);
                });
    }

    @Test
    void securityBeansBackOffWhenExplicitlyDisabled() {
        contextRunner
                .withPropertyValues("lgtm.observability.security.enabled=false")
                .withBean(Tracer.class, () -> mock(Tracer.class))
                .run(context -> {
                    assertThat(context).doesNotHaveBean(SecurityObservationHandler.class);
                });
    }

    @Test
    void metricFilterIsRegisteredByDefault() {
        contextRunner.run(context -> {
            assertThat(context).hasBean("lgtmHistogramMeterFilter");
        });
    }

    @Test
    void metricFilterBacksOffWhenDisabled() {
        contextRunner
                .withPropertyValues("lgtm.observability.metrics.histograms.enabled=false")
                .run(context -> {
                    assertThat(context).doesNotHaveBean(MeterFilter.class);
                });
    }

    @Test
    void debeziumMetricsBinderLoadsWhenDebeziumEmbeddedIsOnTheClasspath() {
        // Guards against a regression to the old @ConditionalOnClass(name =
        // "io.debezium.embedded.EmbeddedEngine") check: that class does not exist in current
        // Debezium versions, so it never matched and this bean was never created.
        contextRunner.run(context -> {
            assertThat(context).hasSingleBean(DebeziumMetricsBinder.class);
        });
    }

    @Test
    void debeziumMetricsBinderBacksOffWhenDebeziumEmbeddedIsAbsent() {
        contextRunner
                .withClassLoader(new FilteredClassLoader(Connect.class))
                .run(context -> {
                    assertThat(context).doesNotHaveBean(DebeziumMetricsBinder.class);
                });
    }

    @Test
    void debeziumMetricsBinderBacksOffWhenExplicitlyDisabled() {
        contextRunner
                .withPropertyValues("lgtm.observability.debezium.jmx.enabled=false")
                .run(context -> {
                    assertThat(context).doesNotHaveBean(DebeziumMetricsBinder.class);
                });
    }
}
