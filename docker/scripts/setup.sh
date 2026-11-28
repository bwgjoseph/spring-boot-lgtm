#!/bin/bash

m1=mongo-1
m2=mongo-2
m3=mongo-3
port=27017
dbzPassword=dbzpassword123

echo "###### Waiting for ${m1} instance startup.."
until mongosh --host ${m1}:${port} --eval 'quit(db.runCommand({ ping: 1 }).ok ? 0 : 2)' &>/dev/null; do
  printf '.'
  sleep 1
done
echo "###### Working ${m1} instance found, initiating user setup & initializing rs setup.."

# setup user + pass and initialize replica sets
mongosh --host ${m1}:${port} <<EOF
var rootUser = 'admin';
var rootPassword = 'password';
var admin = db.getSiblingDB('admin');
admin.auth(rootUser, rootPassword);

var config = {
    "_id": "mgrs",
    "version": 1,
    "members": [
        {
            "_id": 1,
            "host": "${m1}:${port}",
            "priority": 2
        },
        {
            "_id": 2,
            "host": "${m2}:${port}",
            "priority": 1
        },
        {
            "_id": 3,
            "host": "${m3}:${port}",
            "priority": 1,
            "arbiterOnly": true
        }
    ]
};
try {
    var status = rs.status();
    print("Replica set '" + status.set + "' is already initialized, skipping rs.initiate().");
} catch (e) {
    if (e.codeName === 'NotYetInitialized' || e.code === 94) {
        print("Replica set not yet initialized, running rs.initiate()...");
        rs.initiate(config, { force: true });
    } else {
        throw e;
    }
}
rs.status();

// Creating roles/users requires a writable primary - right after rs.initiate() the set
// may still be electing one (observed live: the session ended up on a secondary and
// createRole/createUser failed with NotWritablePrimary). Poll until this connection is
// talking to the primary before proceeding.
var electionAttempts = 0;
while (!db.hello().isWritablePrimary && electionAttempts < 30) {
    print("Waiting for primary election...");
    sleep(1000);
    electionAttempts++;
}
if (!db.hello().isWritablePrimary) {
    throw new Error("No primary elected after 30s, aborting dbz user setup.");
}

// Dedicated, minimally-privileged user for Debezium CDC, instead of sharing the
// admin/root account. Scoped to exactly what Debezium's MongoDB connector needs:
// https://debezium.io/documentation/reference/stable/connectors/mongodb.html#mongodb-permissions
var adminDb = db.getSiblingDB('admin');

function ensureRole(roleName, privileges) {
    try {
        adminDb.createRole({ role: roleName, privileges: privileges, roles: [] });
        print("Created role '" + roleName + "'.");
    } catch (e) {
        if (String(e.message || e).indexOf("already exists") !== -1) {
            print("Role '" + roleName + "' already exists, skipping.");
        } else {
            throw e;
        }
    }
}

function ensureUser(userName, password, roles) {
    try {
        adminDb.createUser({ user: userName, pwd: password, roles: roles });
        print("Created user '" + userName + "'.");
    } catch (e) {
        if (String(e.message || e).indexOf("already exists") !== -1) {
            print("User '" + userName + "' already exists, skipping.");
        } else {
            throw e;
        }
    }
}

// Cluster-wide listDatabases (Debezium needs this to resolve topology).
ensureRole("dbzListDatabases", [
    { resource: { cluster: true }, actions: ["listDatabases"] }
]);
// find + changeStream + listCollections. Must be the wildcard { db: "", collection: "" }
// resource, NOT scoped to "kx" - confirmed live that the MongoDB connector always opens
// one cluster-wide change stream (aggregate with allChangesForCluster: true against the
// admin db) and applies DATABASE_INCLUDE_LIST as a $match stage inside that same
// pipeline, rather than opening a database-scoped change stream. A db-scoped privilege
// gets "not authorized on admin to execute command" even though include.list=kx.
ensureRole("dbzReadChangeStream", [
    { resource: { db: "", collection: "" }, actions: ["find", "changeStream", "listCollections"] }
]);
ensureUser("dbz", "${dbzPassword}", [
    { role: "dbzReadChangeStream", db: "admin" },
    { role: "dbzListDatabases", db: "admin" },
    { role: "read", db: "local" },
    { role: "clusterMonitor", db: "admin" }
]);
EOF
mongoshExitCode=$?
if [ $mongoshExitCode -ne 0 ]; then
    echo "###### mongosh setup script failed with exit code ${mongoshExitCode}"
    exit $mongoshExitCode
fi
echo "setup completed..."