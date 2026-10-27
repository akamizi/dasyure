with Ada.Exceptions;
with Ada.Unchecked_Deallocation;

with Stabbypossum_Log;

package body Stabbypossum_Fetch_Pool is

   type Work_Access is access procedure (Index : Positive);

   --  Finished counts the Work calls that have returned; Run_All waits on
   --  it.  It is the last thing a task touches in a batch, so once Wait
   --  is open nothing refers to the batch any more and it may go.
   protected type Completion (Count : Positive) is
      procedure Done;
      entry Wait;
   private
      Finished : Natural := 0;
   end Completion;

   protected body Completion is
      procedure Done is
      begin
         Finished := Finished + 1;
      end Done;

      entry Wait when Finished = Count is
      begin
         null;
      end Wait;
   end Completion;

   --  Next is the first Index nobody has taken yet; only Board reads or
   --  writes it.
   type Batch (Count : Positive) is limited record
      Work   : Work_Access;
      Next   : Positive := 1;
      Finish : Completion (Count);
   end record;
   type Batch_Access is access all Batch;

   Max_Batches : constant := 64;
   type Batch_Array is array (1 .. Max_Batches) of Batch_Access;

   --  The batches that still have an Index to give.  A batch leaves the
   --  board when its last Index is taken, under this lock.
   protected Board is
      procedure Add (Item : Batch_Access; Added : out Boolean);
      --  The next Index of any batch; blocks until there is one.
      entry Take_Any (Item : out Batch_Access; Index : out Positive);
      --  The next Index of Item; 0 when it has none left.
      procedure Take_Own (Item : Batch_Access; Index : out Natural);
   private
      procedure Take_From (Slot : Positive; Index : out Positive);
      Batches : Batch_Array := [others => null];
      Waiting : Natural := 0;
   end Board;

   protected body Board is
      procedure Take_From (Slot : Positive; Index : out Positive) is
         Item : constant Batch_Access := Batches (Slot);
      begin
         Index := Item.Next;
         if Item.Next = Item.Count then
            Batches (Slot) := null;
            Waiting := Waiting - 1;
         else
            Item.Next := Item.Next + 1;
         end if;
      end Take_From;

      procedure Add (Item : Batch_Access; Added : out Boolean) is
      begin
         Added := False;
         for Slot in Batches'Range loop
            if Batches (Slot) = null then
               Batches (Slot) := Item;
               Waiting := Waiting + 1;
               Added := True;
               return;
            end if;
         end loop;
      end Add;

      entry Take_Any (Item : out Batch_Access; Index : out Positive)
        when Waiting > 0
      is
      begin
         for Slot in Batches'Range loop
            if Batches (Slot) /= null then
               Item := Batches (Slot);
               Take_From (Slot, Index);
               return;
            end if;
         end loop;
         --  Waiting > 0 means a slot is filled: not reached.
         Item := null;
         Index := 1;
      end Take_Any;

      procedure Take_Own (Item : Batch_Access; Index : out Natural) is
      begin
         Index := 0;
         for Slot in Batches'Range loop
            if Batches (Slot) = Item then
               declare
                  Taken : Positive;
               begin
                  Take_From (Slot, Taken);
                  Index := Taken;
               end;
               return;
            end if;
         end loop;
      end Take_Own;
   end Board;

   procedure Run_One (Item : Batch_Access; Index : Positive) is
   begin
      begin
         Item.Work (Index);
      exception
         when Error : others =>
            Stabbypossum_Log.Error_XULF
              (Context => "fetch.pool", Event => "work-failed",
               Reason  => Ada.Exceptions.Exception_Name (Error),
               File    => "src/activitypub/stabbypossum_fetch_pool.adb",
               Line    => 1,
               Site    => "xulf-5e2a9c71-3b8d-4f06-a4e1-8c7d2b6f9a35",
               Extra   =>
                 Stabbypossum_Log.Field ("index", Index)
                 & Stabbypossum_Log.Field
                   ("message", Ada.Exceptions.Exception_Message (Error))
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "index,message,retry");
      end;
      Item.Finish.Done;
   end Run_One;

   --  The tasks are made when a batch first needs them and leave after
   --  Idle_Exit with nothing to do: tasks that never ended would keep a
   --  command-line run from ending, the program waiting on them.
   Idle_Exit : constant Duration := 5.0;

   task type Worker;
   type Worker_Access is access Worker;
   procedure Free is new Ada.Unchecked_Deallocation (Worker, Worker_Access);

   task body Worker is
      Item  : Batch_Access;
      Index : Positive;
   begin
      loop
         Item := null;
         select
            Board.Take_Any (Item, Index);
         or
            delay Idle_Exit;
         end select;
         exit when Item = null;
         Run_One (Item, Index);
      end loop;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "fetch.pool", Event => "worker-stopped",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => "src/activitypub/stabbypossum_fetch_pool.adb",
            Line    => 2,
            Site    => "xulf-7c4e1a93-6d2f-4b58-9e07-3a5b8d1c6f24",
            Extra   => Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "retry");
   end Worker;

   type Worker_Array is array (1 .. Max_Parallel - 1) of Worker_Access;

   --  Makes the tasks that are missing; frees the ones that have ended.
   protected Crew is
      procedure Fill;
   private
      Workers : Worker_Array := [others => null];
   end Crew;

   protected body Crew is
      procedure Fill is
      begin
         for Slot of Workers loop
            if Slot /= null and then Slot'Terminated then
               Free (Slot);
            end if;
            if Slot = null then
               Slot := new Worker;
            end if;
         end loop;
      end Fill;
   end Crew;

   procedure Run_All
     (Count : Natural;
      Work  : not null access procedure (Index : Positive))
   is
   begin
      if Count = 0 then
         return;
      elsif Count = 1 then
         Work (1);
         return;
      end if;

      declare
         --  Lives until Item.Finish.Wait returns below: nothing calls it
         --  after that.
         procedure Call (Index : Positive) is
         begin
            Work (Index);
         end Call;

         Item  : aliased Batch (Count);
         Added : Boolean;
         Index : Natural;
      begin
         Item.Work := Call'Unrestricted_Access;
         Crew.Fill;
         Board.Add (Item'Unchecked_Access, Added);
         if not Added then
            --  The board is full: this batch runs here, one at a time,
            --  as it did before there was a pool.
            for I in 1 .. Count loop
               Run_One (Item'Unchecked_Access, I);
            end loop;
         else
            loop
               Board.Take_Own (Item'Unchecked_Access, Index);
               exit when Index = 0;
               Run_One (Item'Unchecked_Access, Index);
            end loop;
         end if;
         Item.Finish.Wait;
      end;
   end Run_All;

end Stabbypossum_Fetch_Pool;
