package com.bwgjoseph.observability.debezium;

import io.debezium.config.CommonConnectorConfig;
import io.debezium.config.Configuration;
import io.debezium.connector.mongodb.MongoDbConnectorConfig;
import io.debezium.embedded.EmbeddedEngineConfig;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;

@org.springframework.context.annotation.Configuration
public class DebeziumConnectorConfig {
    // based off https://debezium.io/documentation/reference/2.2/connectors/mongodb.html#mongodb-connector-properties

    // Spring Boot auto-binds the DEBEZIUM_MONGODB_CONNECTION_STRING env var to this
    // property (relaxed binding), so production behavior is unchanged - reading it via
    // @Value instead of System.getenv() directly lets tests override it with
    // @DynamicPropertySource (e.g. to point at a Testcontainers MongoDB instance).
    @Bean
    public Configuration mongodbConnector(
            // Dedicated, minimally-privileged "dbz" user (see docker/scripts/setup.sh and
            // deployment/<env>/values-mongodb.yaml's initdbScripts) instead of sharing the
            // admin/root account - Debezium only needs find/changeStream/listCollections
            // (cluster-wide - the connector always opens one deployment-level change stream
            // and filters by DATABASE_INCLUDE_LIST itself), listDatabases, and
            // clusterMonitor, never write access.
            @Value("${debezium.mongodb.connection-string:mongodb://dbz:dbzpassword123@localhost:27017/kx?authSource=admin&replicaSet=mgrs}")
            String connectionString) {
        return Configuration.create()
                // engine properties
                .with(EmbeddedEngineConfig.ENGINE_NAME, "sbd-mongodb-cdc")
                .with(EmbeddedEngineConfig.CONNECTOR_CLASS, "io.debezium.connector.mongodb.MongoDbConnector")
                .with(EmbeddedEngineConfig.OFFSET_STORAGE, "org.apache.kafka.connect.storage.FileOffsetBackingStore")
                // Absolute path under a mounted PVC (see deployment/<env>/app.yaml) so offsets
                // survive pod restarts - a relative path would resolve against the container's
                // working directory, which is not persisted, forcing a full Mongo resnapshot on
                // every restart.
                .with(EmbeddedEngineConfig.OFFSET_STORAGE_FILE_FILENAME, "/data/debezium/offsets.dat")
                .with(EmbeddedEngineConfig.OFFSET_FLUSH_INTERVAL_MS, "60000")
                // connector specific properties
                .with(CommonConnectorConfig.TOPIC_PREFIX, "kx-connector")
                .with(CommonConnectorConfig.SNAPSHOT_DELAY_MS, "100")
                // .with(CommonConnectorConfig.SNAPSHOT_FETCH_SIZE, "0") // has default
                .with(CommonConnectorConfig.SCHEMA_NAME_ADJUSTMENT_MODE, "none") // has default
                .with(CommonConnectorConfig.EVENT_PROCESSING_FAILURE_HANDLING_MODE, CommonConnectorConfig.EventProcessingFailureHandlingMode.FAIL)
                // mongo connector specific properties
                .with(MongoDbConnectorConfig.CONNECTION_STRING, connectionString)
                .with(MongoDbConnectorConfig.SSL_ENABLED, "false") // default false
                // .with(MongoDbConnectorConfig.SSL_ALLOW_INVALID_HOSTNAMES, "false") // has default
                .with(MongoDbConnectorConfig.DATABASE_INCLUDE_LIST, "kx") // default empty
                // .with(MongoDbConnectorConfig.DATABASE_EXCLUDE_LIST, "") // has default
                // .with(MongoDbConnectorConfig.COLLECTION_INCLUDE_LIST, "") // has default
                // .with(MongoDbConnectorConfig.COLLECTION_EXCLUDE_LIST, "") // has default
//                 .with(MongoDbConnectorConfig.SNAPSHOT_MODE, "initial") // has default
//                .with(MongoDbConnectorConfig.CAPTURE_MODE, "change_streams_update_full_with_pre_image") // has default
                // .with(MongoDbConnectorConfig.FIELD_EXCLUDE_LIST, "") // has default
                // .with(MongoDbConnectorConfig.FIELD_RENAMES, "") // has default
                // .with(MongoDbConnectorConfig.SNAPSHOT_MAX_THREADS, "1") // has default
                // .with(MongoDbConnectorConfig.TOMBSTONES_ON_DELETE, "true") // has default
                .build();
    }
}