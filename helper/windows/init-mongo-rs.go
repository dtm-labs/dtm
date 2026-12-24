//go:build ignore

// This program turns the local mongod into a single node replica set, and waits until it is writable.
package main

import (
	"context"
	"log"
	"time"

	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/mongo"
	"go.mongodb.org/mongo-driver/mongo/options"
)

func main() {
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	client, err := mongo.Connect(ctx, options.Client().ApplyURI("mongodb://localhost:27017/?directConnection=true"))
	if err != nil {
		log.Fatal(err)
	}
	admin := client.Database("admin")
	members := bson.A{bson.M{"_id": 0, "host": "localhost:27017"}}
	err = admin.RunCommand(ctx, bson.D{{Key: "replSetInitiate", Value: bson.M{"_id": "rs0", "members": members}}}).Err()
	if err != nil {
		log.Fatal(err)
	}
	for ctx.Err() == nil {
		var hello struct {
			IsWritablePrimary bool `bson:"isWritablePrimary"`
		}
		err = admin.RunCommand(ctx, bson.D{{Key: "hello", Value: 1}}).Decode(&hello)
		if err == nil && hello.IsWritablePrimary {
			log.Print("mongo is up")
			return
		}
		time.Sleep(200 * time.Millisecond)
	}
	log.Fatalf("mongo did not become primary, last error: %v", err)
}
