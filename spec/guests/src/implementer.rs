//! Implements the interfaces with as little as possible.

wit_bindgen::generate!({ world: "implementer", path: "wit" });

use exports::test::kinds::objects::{self, Document, FileBorrow, GuestFile, Slot};
use exports::test::kinds::transfers;
use exports::test::kinds::values::{self, Nested, Scalars, Shape};
use std::cell::{Cell, RefCell};
use std::sync::atomic::{AtomicU32, Ordering};
use wit_bindgen::rt::async_support::ErrorContext;
use wit_bindgen::{FutureReader, StreamReader};

struct Component;

export!(Component);

static LEVEL: AtomicU32 = AtomicU32::new(0);

impl values::Guest for Component {
    fn echo_scalars(value: Scalars) -> Scalars {
        value
    }

    fn echo_nested(value: Nested) -> Nested {
        value
    }

    fn invert(value: Result<(), ()>) -> Result<(), ()> {
        if value.is_ok() { Err(()) } else { Ok(()) }
    }

    fn check(value: Result<u32, Shape>) -> Result<(), Shape> {
        value.map(|_| ())
    }

    fn describe(error: ErrorContext) -> String {
        format!("guest: {}", error.debug_message())
    }

    async fn slow(value: Shape, end: u32) -> Option<Shape> {
        for _ in 0..end {
            wit_bindgen::yield_async().await;
        }
        (end > 0).then_some(value)
    }

    fn level() -> u32 {
        LEVEL.load(Ordering::Relaxed)
    }

    fn set_level(value: u32) -> Result<(), String> {
        if value > 100 {
            return Err(format!("{value} is too high"));
        }
        LEVEL.store(value, Ordering::Relaxed);
        Ok(())
    }
}

struct MyFile {
    name: RefCell<String>,
    mode: Cell<u8>,
}

impl MyFile {
    fn named(name: String) -> Self {
        MyFile { name: RefCell::new(name), mode: Cell::new(0) }
    }
}

/// The number of files that were dropped is the mode of the next one.
static DROPPED: AtomicU32 = AtomicU32::new(0);

impl Drop for MyFile {
    fn drop(&mut self) {
        DROPPED.fetch_add(1, Ordering::Relaxed);
    }
}

impl GuestFile for MyFile {
    fn new(name: String) -> Self {
        let file = MyFile::named(name);
        file.mode.set(DROPPED.load(Ordering::Relaxed) as u8);
        file
    }

    fn name(&self) -> String {
        self.name.borrow().clone()
    }

    fn rename(&self, name: String) {
        *self.name.borrow_mut() = name;
    }

    async fn size(&self) -> u64 {
        wit_bindgen::yield_async().await;
        self.name.borrow().len() as u64
    }

    fn open(name: String) -> Result<objects::File, String> {
        if name.is_empty() {
            return Err("a file needs a name".to_string());
        }
        Ok(objects::File::new(MyFile::named(name)))
    }

    fn mode(&self) -> u8 {
        self.mode.get()
    }

    fn set_mode(&self, value: u8) {
        self.mode.set(value);
    }
}

impl objects::Guest for Component {
    type File = MyFile;

    fn merge(files: Vec<FileBorrow<'_>>, target: objects::File) -> Slot {
        let names: Vec<_> = files.iter().map(|file| file.get::<MyFile>().name()).collect();
        let label = target.get::<MyFile>().name();
        target.get::<MyFile>().rename(names.join("+"));
        Slot { label, file: target }
    }

    fn take(slot: Slot) -> Option<Document> {
        (slot.label != "nothing").then_some(slot.file)
    }
}

impl transfers::Guest for Component {
    async fn bytes(mut data: StreamReader<u8>) -> StreamReader<u8> {
        let (mut writer, reader) = wit_stream::new();
        wit_bindgen::spawn_local(async move {
            while let Some(byte) = data.next().await {
                if !writer.write_all(vec![byte.wrapping_add(1)]).await.is_empty() {
                    break;
                }
            }
        });
        reader
    }

    async fn shapes(mut items: StreamReader<Shape>) -> StreamReader<Shape> {
        let (mut writer, reader) = wit_stream::new();
        wit_bindgen::spawn_local(async move {
            while let Some(shape) = items.next().await {
                if !writer.write_all(vec![shape]).await.is_empty() {
                    break;
                }
            }
        });
        reader
    }

    async fn files(mut items: StreamReader<objects::File>) -> StreamReader<objects::File> {
        let (mut writer, reader) = wit_stream::new();
        wit_bindgen::spawn_local(async move {
            while let Some(file) = items.next().await {
                let name = file.get::<MyFile>().name();
                file.get::<MyFile>().rename(name + "!");
                writer.write_all(vec![file]).await;
            }
        });
        reader
    }

    async fn count(ticks: StreamReader<()>) -> u32 {
        ticks.collect().await.len() as u32
    }

    async fn later(value: FutureReader<Shape>) -> FutureReader<Result<Shape, String>> {
        let (writer, reader) = wit_future::new(|| Err("never".to_string()));
        wit_bindgen::spawn_local(async move {
            let _ = writer.write(Ok(value.await)).await;
        });
        reader
    }

    async fn signal(before: FutureReader<()>) -> FutureReader<()> {
        let (writer, reader) = wit_future::new(|| ());
        wit_bindgen::spawn_local(async move {
            before.await;
            let _ = writer.write(()).await;
        });
        reader
    }
}
