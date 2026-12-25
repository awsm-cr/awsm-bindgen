//! Passes all calls on to the host.

wit_bindgen::generate!({ world: "caller", path: "wit" });

use exports::test::kinds::passed_on;
use test::kinds::objects::{self, File, Slot};
use test::kinds::transfers;
use test::kinds::values::{self, Nested, Scalars, Shape};
use wit_bindgen::rt::async_support::ErrorContext;
use wit_bindgen::{FutureReader, StreamReader};

struct Component;

export!(Component);

impl Guest for Component {
    fn run(note: Note) -> u64 {
        log(&note);
        clock::now()
    }
}

impl exports::clock::Guest for Component {
    fn now() -> u64 {
        clock::now() + 1
    }
}

impl passed_on::Guest for Component {
    fn echo_scalars(value: Scalars) -> Scalars {
        values::echo_scalars(&value)
    }

    fn echo_nested(value: Nested) -> Nested {
        values::echo_nested(&value)
    }

    fn invert(value: Result<(), ()>) -> Result<(), ()> {
        values::invert(value)
    }

    fn check(value: Result<u32, Shape>) -> Result<(), Shape> {
        values::check(value.as_ref().map(|number| *number))
    }

    fn describe(error: ErrorContext) -> String {
        values::describe(error)
    }

    async fn slow(value: Shape, end: u32) -> Option<Shape> {
        values::slow(value, end).await
    }

    fn exchange_level(value: u32) -> Result<u32, String> {
        let before = values::level();
        values::set_level(value)?;
        Ok(before)
    }

    async fn use_file(name: String) -> Vec<String> {
        let file = File::new(&name);
        let mut seen = vec![file.name(), file.size().await.to_string()];
        file.rename("renamed");
        file.set_mode(file.mode() + 1);
        seen.push(file.name());
        seen.push(file.mode().to_string());
        seen
    }

    fn open(name: String) -> Result<File, String> {
        File::open(&name)
    }

    fn merge(first: &File, second: &File, target: File) -> Slot {
        objects::merge(&[first, second], target)
    }

    fn take(slot: Slot) -> Option<File> {
        objects::take(slot)
    }

    async fn bytes(data: StreamReader<u8>) -> StreamReader<u8> {
        transfers::bytes(data).await
    }

    async fn shapes(items: StreamReader<Shape>) -> StreamReader<Shape> {
        transfers::shapes(items).await
    }

    async fn files(items: StreamReader<File>) -> StreamReader<File> {
        transfers::files(items).await
    }

    async fn count(ticks: StreamReader<()>) -> u32 {
        transfers::count(ticks).await
    }

    async fn later(value: FutureReader<Shape>) -> FutureReader<Result<Shape, String>> {
        transfers::later(value).await
    }

    async fn signal(before: FutureReader<()>) -> FutureReader<()> {
        transfers::signal(before).await
    }
}
