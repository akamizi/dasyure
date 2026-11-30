with Ada.Task_Attributes;
with Ada.Task_Identification;

with GNAT.Secondary_Stack_Info;

with Stabbypossum_Log;

package body Stabbypossum_SS_Watch is

   First : constant Long_Long_Integer := Threshold;

   --  The next threshold of this task, its own: a task attribute.
   package Next_Threshold is new Ada.Task_Attributes
     (Attribute => Long_Long_Integer, Initial_Value => First);

   procedure Note (What : String) is
      Peak : constant Long_Long_Integer := GNAT.Secondary_Stack_Info.SS_Get_Max;
      Next : Long_Long_Integer := Next_Threshold.Value;
   begin
      if Peak < Next then
         return;
      end if;
      while Next <= Peak and then Next < Long_Long_Integer'Last / 2 loop
         Next := Next * 2;
      end loop;
      Next_Threshold.Set_Value (Next);
      Stabbypossum_Log.Info_XULF
        (Context => "memory.secondary-stack",
         Event   => "grew",
         Reason  => "new-high-water-mark",
         File    => "src/helpers/stabbypossum_ss_watch.adb",
         Line    => 1,
         Site    => "xulf-4d1b7e93-2c58-4a06-9f3e-8b6a1c0d5e27",
         Extra   =>
           Stabbypossum_Log.Field
             ("task",
              Ada.Task_Identification.Image
                (Ada.Task_Identification.Current_Task))
           & Stabbypossum_Log.Field ("peak-bytes", Long_Long_Integer'Image (Peak))
           & Stabbypossum_Log.Field ("doing", What)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "task,peak-bytes,doing,retry");
   exception
      --  A measurement never fails the work it measures; said, if the
      --  log itself still can.
      when others =>
         begin
            Stabbypossum_Log.Error_XULF
              (Context => "memory.secondary-stack",
               Event   => "not-measured",
               Reason  => "exception",
               File    => "src/helpers/stabbypossum_ss_watch.adb",
               Line    => 1,
               Site    => "xulf-7e2c9a51-6d34-4b80-a1f7-3c9e5b2d8f06",
               Extra   => Stabbypossum_Log.Field ("retry", "next-request"),
               Required_Fields => "retry");
         exception
            when others =>
               null;
         end;
   end Note;

   procedure Note_Response (What : String; Bytes : Natural) is
   begin
      if Bytes < Threshold then
         return;
      end if;
      Stabbypossum_Log.Info_XULF
        (Context => "http.response",
         Event   => "large",
         Reason  => "over-threshold",
         File    => "src/helpers/stabbypossum_ss_watch.adb",
         Line    => 1,
         Site    => "xulf-7291c781-3cc0-45af-9ff0-14aae2e3958f",
         Extra   =>
           Stabbypossum_Log.Field ("doing", What)
           & Stabbypossum_Log.Field ("bytes", Bytes)
           & Stabbypossum_Log.Field
               ("task-peak-bytes",
                Long_Long_Integer'Image (GNAT.Secondary_Stack_Info.SS_Get_Max))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "doing,bytes,task-peak-bytes,retry");
   exception
      --  A measurement never fails the request it measures; said, if the
      --  log itself still can.
      when others =>
         begin
            Stabbypossum_Log.Error_XULF
              (Context => "http.response",
               Event   => "not-measured",
               Reason  => "exception",
               File    => "src/helpers/stabbypossum_ss_watch.adb",
               Line    => 1,
               Site    => "xulf-29ed7066-8ecd-4cd9-b46d-3e3e489bac25",
               Extra   => Stabbypossum_Log.Field ("retry", "next-request"),
               Required_Fields => "retry");
         exception
            when others =>
               null;
         end;
   end Note_Response;

end Stabbypossum_SS_Watch;
