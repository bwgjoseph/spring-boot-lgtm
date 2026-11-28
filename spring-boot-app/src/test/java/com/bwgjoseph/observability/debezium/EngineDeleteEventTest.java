package com.bwgjoseph.observability.debezium;

import ch.qos.logback.classic.Logger;
import ch.qos.logback.classic.spi.ILoggingEvent;
import ch.qos.logback.core.read.ListAppender;
import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoCollection;
import org.bson.Document;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.slf4j.LoggerFactory;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.mongodb.MongoDBContainer;
import org.testcontainers.utility.DockerImageName;

import java.time.Duration;

import static org.assertj.core.api.Assertions.assertThat;
import static org.awaitility.Awaitility.await;

/**
 * Guards against a regression that was suspected - but, verified live here, does not
 * actually occur - where deleting a MongoDB document would crash the CDC connector.
 *
 * <p>MongoDB does emit a genuine tombstone change event on delete
 * (TOMBSTONES_ON_DELETE=true): a {@code org.apache.kafka.connect.source.SourceRecord}
 * whose own {@code value()} is null. However, Engine's notifying() callback receives an
 * {@code io.debezium.embedded.EmbeddedEngineChangeEvent}, and {@code record.value()} on
 * *that* type returns the wrapped SourceRecord itself, which is never null - the
 * tombstone's null value lives one level deeper, at {@code record.value().value()}, which
 * Engine never calls. So {@code record.value().toString()} cannot NPE here, confirmed by
 * inspecting the actual runtime types and nullness of all 4 records produced by this
 * test's insert/delete/insert sequence (snapshot-read, delete, tombstone, insert).
 *
 * <p>This test still earns its place as a regression guard: it proves end-to-end that a
 * delete does not kill the connector, which is the property that actually matters,
 * regardless of which exact mechanism would have been responsible for a crash.
 *
 * <p>Uses the raw MongoDB driver (not Spring Data's MongoTemplate) because
 * SpringBootObservabilityApplication deliberately excludes MongoAutoConfiguration/
 * DataMongoAutoConfiguration - there is no MongoTemplate bean in this application.
 */
@Testcontainers
@SpringBootTest
class EngineDeleteEventTest {

    private static final String DATABASE = "kx";
    private static final String COLLECTION = "engine_delete_event_test";

    @Container
    static MongoDBContainer mongoDBContainer = new MongoDBContainer(DockerImageName.parse("mongo:latest"))
            .withReplicaSet();

    /**
     * {@code MongoDBContainer.getReplicaSetUrl(...)} never actually appends the
     * {@code replicaSet} query parameter in this Testcontainers version (confirmed by
     * inspecting its output directly), even though {@code .withReplicaSet()} does
     * configure the server as an actual replica set internally (named {@code docker-rs} -
     * confirmed via the driver's own connection logs). Debezium's strict connection-string
     * validation rejects a replica-set server with no {@code replicaSet} param in the URI,
     * so it has to be appended manually here.
     *
     * <p>{@code directConnection=true} is also required: the single-node replica set
     * advertises its internal Docker container hostname (e.g. {@code ca587a06a554}) as
     * the primary, which isn't resolvable from the host network - this tells the driver to
     * trust the host:port given directly instead of following that advertised address.
     */
    private static String replicaSetUrl(String database) {
        return mongoDBContainer.getReplicaSetUrl(database) + "?replicaSet=docker-rs&directConnection=true";
    }

    @DynamicPropertySource
    static void mongoProperties(DynamicPropertyRegistry registry) {
        registry.add("debezium.mongodb.connection-string", () -> replicaSetUrl(DATABASE));
    }

    private static MongoClient mongoClient;
    private static MongoCollection<Document> collection;

    @BeforeAll
    static void connectDirectlyToContainer() {
        mongoClient = MongoClients.create(replicaSetUrl(DATABASE));
        collection = mongoClient.getDatabase(DATABASE).getCollection(COLLECTION);
    }

    @AfterAll
    static void closeMongoClient() {
        if (mongoClient != null) {
            mongoClient.close();
        }
    }

    private ListAppender<ILoggingEvent> logAppender;

    @BeforeEach
    void attachLogAppender() {
        logAppender = new ListAppender<>();
        logAppender.start();
        engineLogger().addAppender(logAppender);
    }

    @AfterEach
    void detachLogAppender() {
        engineLogger().detachAppender(logAppender);
    }

    private Logger engineLogger() {
        return (Logger) LoggerFactory.getLogger(Engine.class);
    }

    @Test
    void engineKeepsProcessingEventsAfterADelete() {
        // 1. Confirm the engine is alive and consuming insert events before the delete.
        insertMarkerDocument("before-delete");
        awaitCdcEventCaptured("before-delete");

        // 2. Delete every document - this produces both a delete (op=d) change event and
        //    a genuine tombstone event (SourceRecord.value() == null) a moment later.
        long deletedCount = collection.deleteMany(new Document()).getDeletedCount();
        assertThat(deletedCount).as("documents actually deleted").isGreaterThan(0);

        // 3. If either of those events crashed the engine, it would be dead by now and
        //    this insert would never be picked up. If it's still alive, the marker shows
        //    up as before.
        insertMarkerDocument("after-delete");
        awaitCdcEventCaptured("after-delete");
    }

    private void insertMarkerDocument(String marker) {
        collection.insertOne(new Document("last_test_id", marker));
    }

    private void awaitCdcEventCaptured(String marker) {
        await().atMost(Duration.ofSeconds(60)).untilAsserted(() ->
                assertThat(logAppender.list)
                        .as("'CDC Event captured' log containing marker '%s'", marker)
                        .anyMatch(event -> event.getFormattedMessage().contains("CDC Event captured")
                                && event.getFormattedMessage().contains(marker))
        );
    }
}
