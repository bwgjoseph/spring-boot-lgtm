package com.bwgjoseph.observability.starter.resource;

import io.opentelemetry.api.common.AttributeKey;
import io.opentelemetry.sdk.resources.Resource;
import org.junit.jupiter.api.Test;
import org.springframework.boot.autoconfigure.AutoConfigurations;
import org.springframework.boot.info.BuildProperties;
import org.springframework.boot.test.context.runner.ApplicationContextRunner;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

import java.util.Properties;

import static org.assertj.core.api.Assertions.assertThat;

class LgtmResourceAutoConfigurationTest {

    private final ApplicationContextRunner contextRunner = new ApplicationContextRunner()
            .withConfiguration(AutoConfigurations.of(LgtmResourceAutoConfiguration.class));

    @Test
    void createsResourceWithServiceNameFromApplicationName() {
        contextRunner
                .withPropertyValues("spring.application.name=my-service")
                .run(context -> {
                    assertThat(context).hasSingleBean(Resource.class);
                    Resource resource = context.getBean(Resource.class);
                    assertThat(resource.getAttribute(AttributeKey.stringKey("service.name"))).isEqualTo("my-service");
                });
    }

    @Test
    void omitsServiceNameWhenApplicationNameIsBlank() {
        contextRunner.run(context -> {
            Resource resource = context.getBean(Resource.class);
            assertThat(resource.getAttribute(AttributeKey.stringKey("service.name"))).isNull();
        });
    }

    @Test
    void includesServiceVersionWhenBuildPropertiesBeanIsPresent() {
        contextRunner
                .withUserConfiguration(BuildPropertiesConfig.class)
                .run(context -> {
                    Resource resource = context.getBean(Resource.class);
                    assertThat(resource.getAttribute(AttributeKey.stringKey("service.version"))).isEqualTo("1.2.3");
                });
    }

    @Test
    void omitsServiceVersionWhenNoBuildPropertiesBeanExists() {
        contextRunner.run(context -> {
            Resource resource = context.getBean(Resource.class);
            assertThat(resource.getAttribute(AttributeKey.stringKey("service.version"))).isNull();
        });
    }

    @Test
    void deploymentEnvironmentPrefersTheLgtmPropertyOverTheEnvironmentVariableFallback() {
        contextRunner
                .withPropertyValues(
                        "lgtm.observability.resource.environment=staging",
                        "ENVIRONMENT=production")
                .run(context -> {
                    Resource resource = context.getBean(Resource.class);
                    assertThat(resource.getAttribute(AttributeKey.stringKey("deployment.environment"))).isEqualTo("staging");
                });
    }

    @Test
    void deploymentEnvironmentFallsBackToEnvironmentVariableWhenLgtmPropertyIsUnset() {
        contextRunner
                .withPropertyValues("ENVIRONMENT=production")
                .run(context -> {
                    Resource resource = context.getBean(Resource.class);
                    assertThat(resource.getAttribute(AttributeKey.stringKey("deployment.environment"))).isEqualTo("production");
                });
    }

    @Test
    void omitsDeploymentEnvironmentWhenNeitherIsSet() {
        contextRunner.run(context -> {
            Resource resource = context.getBean(Resource.class);
            assertThat(resource.getAttribute(AttributeKey.stringKey("deployment.environment"))).isNull();
        });
    }

    @Test
    void backsOffWhenExplicitlyDisabled() {
        contextRunner
                .withPropertyValues("lgtm.observability.resource.enabled=false")
                .run(context -> assertThat(context).doesNotHaveBean(Resource.class));
    }

    @Test
    void respectsAnApplicationDefinedReplacementBean() {
        contextRunner
                .withUserConfiguration(CustomResourceConfig.class)
                .run(context -> {
                    assertThat(context).hasSingleBean(Resource.class);
                    Resource resource = context.getBean(Resource.class);
                    assertThat(resource.getAttribute(AttributeKey.stringKey("service.name"))).isEqualTo("overridden");
                });
    }

    @Configuration(proxyBeanMethods = false)
    static class BuildPropertiesConfig {
        @Bean
        BuildProperties buildProperties() {
            Properties props = new Properties();
            props.put("version", "1.2.3");
            props.put("group", "com.bwgjoseph");
            props.put("artifact", "test");
            return new BuildProperties(props);
        }
    }

    @Configuration(proxyBeanMethods = false)
    static class CustomResourceConfig {
        @Bean(name = "lgtmOpenTelemetryResource")
        Resource lgtmOpenTelemetryResource() {
            return Resource.create(io.opentelemetry.api.common.Attributes.of(
                    AttributeKey.stringKey("service.name"), "overridden"));
        }
    }
}
