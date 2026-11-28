package com.bwgjoseph.observability.starter.logging;

import org.junit.jupiter.api.Test;
import org.springframework.boot.SpringApplication;
import org.springframework.core.Ordered;
import org.springframework.core.env.ConfigurableEnvironment;
import org.springframework.core.env.MapPropertySource;
import org.springframework.core.env.StandardEnvironment;

import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;

class LgtmLoggingEnvironmentPostProcessorTest {

    private static final String PROPERTY_NAME = "logging.pattern.correlation";
    private static final String DEFAULT_PATTERN = "[${spring.application.name:},%X{traceId:-},%X{spanId:-},%X{userId:-}]";

    private final LgtmLoggingEnvironmentPostProcessor postProcessor = new LgtmLoggingEnvironmentPostProcessor();
    private final SpringApplication application = new SpringApplication();

    @Test
    void injectsDefaultCorrelationPatternWhenNotAlreadySet() {
        ConfigurableEnvironment environment = new StandardEnvironment();

        postProcessor.postProcessEnvironment(environment, application);

        // Read the raw property source value rather than the resolved environment
        // property - getProperty() would resolve the ${spring.application.name:}
        // placeholder inside the pattern itself, which isn't what this test is about.
        assertThat(environment.getPropertySources().get("lgtmLoggingDefaults"))
                .isNotNull()
                .extracting(source -> source.getProperty(PROPERTY_NAME))
                .isEqualTo(DEFAULT_PATTERN);
    }

    @Test
    void doesNotOverrideAnExplicitlyConfiguredPattern() {
        ConfigurableEnvironment environment = new StandardEnvironment();
        String customPattern = "[CUSTOM]";
        environment.getPropertySources().addFirst(
                new MapPropertySource("applicationConfig", Map.of(PROPERTY_NAME, customPattern)));

        postProcessor.postProcessEnvironment(environment, application);

        assertThat(environment.getProperty(PROPERTY_NAME)).isEqualTo(customPattern);
    }

    @Test
    void addsNothingWhenExplicitlyDisabled() {
        ConfigurableEnvironment environment = new StandardEnvironment();
        environment.getPropertySources().addFirst(new MapPropertySource("applicationConfig",
                Map.of("lgtm.observability.logging.correlation.enabled", "false")));

        postProcessor.postProcessEnvironment(environment, application);

        assertThat(environment.containsProperty(PROPERTY_NAME)).isFalse();
    }

    @Test
    void runsAtLowestPrecedenceSoApplicationConfigAlwaysWins() {
        assertThat(postProcessor.getOrder()).isEqualTo(Ordered.LOWEST_PRECEDENCE);
    }
}
