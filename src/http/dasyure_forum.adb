with Ada.Calendar.Conversions;
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Containers.Indefinite_Ordered_Sets;

with Dasyure_Forum_Helpers;
with Dasyure_Queue_Common;
with Dasyure_Storage;

package body Dasyure_Forum is
   use Dasyure_Forum_Helpers;
   use Dasyure_JSON;
   use type Dasyure_JSON.Value_Kind;

   package ID_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);
   package Lead_Maps is new Ada.Containers.Indefinite_Ordered_Maps
     (String, String);

   --  A clock a little fast is no date in the future.
   Clock_Error : constant := 300;

   --  An id, or an object that has one.
   function ID_In (Item : Value) return String is
     (if Kind (Item) = String_Value then As_String (Item)
      elsif Kind (Item) = Object_Value then String_Field (Item, "id")
      else "");

   function Parent_Of (Object : Value) return String is
     (if Kind (Object) = Object_Value
      then ID_In (Field (Object, "inReplyTo")) else "");

   function Unix_Time (Date : Ada.Calendar.Time) return Long_Long_Integer is
     (Long_Long_Integer (Ada.Calendar.Conversions.To_Unix_Time (Date)));

   --  0 when there is no date that can be read.
   function Published (Object : Value) return Long_Long_Integer is
   begin
      return Unix_Time
        (Dasyure_Queue_Common.Parse_ISO_UTC
           (String_Field (Object, "published")));
   exception
      when others =>
         return 0;
   end Published;

   --  Known: the leads found so far, for whoever climbs more than once.
   function Lead_Of
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Shown  : not null access function (Object : Value) return Boolean;
      Known  : in out Lead_Maps.Map) return String
   is
      package Marks renames Dasyure_Forum_Marks;
      Path : Marks.ID_Vectors.Vector;  --  from ID up
      Seen : ID_Sets.Set;
      Best : Unbounded_String;         --  the topmost shown so far
      Here : Unbounded_String := To_Unbounded_String (ID);

      --  The posts from Here up answer each other in a ring, which has no
      --  top: the lead is the first by name, wherever it was entered.
      procedure Choose_In_Ring is
         Inside : Boolean := False;
         First  : Unbounded_String;
         Object : Value;
      begin
         for Step of Path loop
            Inside := Inside or else Step = Here;
            if Inside
              and then (First = "" or else Step < First)
              and then Dasyure_Storage.Get_Object
                (Config, To_String (Step), Object)
              and then Shown (Object)
            then
               First := Step;
            end if;
         end loop;
         if First /= "" then
            Best := First;
         end if;
      end Choose_In_Ring;
   begin
      for Step in 0 .. Max_Climb loop
         exit when Here = "";
         if Known.Contains (To_String (Here)) then
            if Known (To_String (Here)) /= "" then
               Best := To_Unbounded_String (Known (To_String (Here)));
            end if;
            exit;
         elsif Seen.Contains (To_String (Here)) then
            Choose_In_Ring;
            exit;
         end if;
         declare
            Object : Value;
         begin
            exit when not Dasyure_Storage.Get_Object
              (Config, To_String (Here), Object);
            if Shown (Object) then
               Best := Here;
            end if;
            Path.Append (Here);
            Seen.Include (To_String (Here));
            Here := To_Unbounded_String (Parent_Of (Object));
         end;
      end loop;
      Known.Include (ID, To_String (Best));
      return To_String (Best);
   end Lead_Of;

   function Lead_Of
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Shown  : not null access function (Object : Value) return Boolean)
      return String
   is
      Known : Lead_Maps.Map;
   begin
      return Lead_Of (Config, ID, Shown, Known);
   end Lead_Of;

   --  Process gets each reply below Lead that is shown, the nearest first.
   procedure Walk
     (Config  : Dasyure_Server_Config.Server_Config;
      Lead    : String;
      Shown   : not null access function (Object : Value) return Boolean;
      Process : not null access procedure (ID : String; Object : Value))
   is
      Seen  : ID_Sets.Set;
      Queue : Dasyure_Forum_Marks.ID_Vectors.Vector;
      At_ID : Positive := 1;

      procedure Add_Children (ID : String) is
         Children : constant Value :=
           Dasyure_Storage.Object_Children (Config, ID);
      begin
         if Kind (Children) = Array_Value then
            for I in 1 .. Length (Children) loop
               exit when Natural (Queue.Length) >= Max_Walk;
               declare
                  Child : constant String := ID_In (Element (Children, I));
               begin
                  if Child /= "" and then not Seen.Contains (Child) then
                     Seen.Include (Child);
                     Queue.Append (To_Unbounded_String (Child));
                  end if;
               end;
            end loop;
         end if;
      end Add_Children;
   begin
      Seen.Include (Lead);
      Add_Children (Lead);
      while At_ID <= Natural (Queue.Length) loop
         declare
            ID     : constant String := To_String (Queue (At_ID));
            Object : Value;
         begin
            if Dasyure_Storage.Get_Object (Config, ID, Object) then
               if Shown (Object) then
                  Process (ID, Object);
               end if;
               Add_Children (ID);
            end if;
         end;
         At_ID := At_ID + 1;
      end loop;
   end Walk;

   function Replies_Of
     (Config : Dasyure_Server_Config.Server_Config;
      Lead   : String;
      Shown  : not null access function (Object : Value) return Boolean)
      return Dasyure_Forum_Marks.ID_Vectors.Vector
   is
      Result : Dasyure_Forum_Marks.ID_Vectors.Vector;

      procedure Add (ID : String; Object : Value) is
         pragma Unreferenced (Object);
      begin
         Result.Append (To_Unbounded_String (ID));
      end Add;
   begin
      Walk (Config, Lead, Shown, Add'Access);
      return Result;
   end Replies_Of;

   function Is_New_Reply
     (Object           : Value;
      Reader, Lead, ID : String;
      Marks            : Dasyure_Forum_Marks.Marks) return Boolean is
     (Is_New
        (By_Reader => ID_In (Field (Object, "attributedTo")) = Reader,
         Read      => Dasyure_Forum_Marks.Is_Read (Marks, ID),
         Opened    => Dasyure_Forum_Marks.Is_Opened (Marks, Lead),
         Published => Published (Object),
         Since     => Dasyure_Forum_Marks.Since (Marks)));

   function Is_New_Reply
     (Config           : Dasyure_Server_Config.Server_Config;
      Reader, Lead, ID : String;
      Marks            : Dasyure_Forum_Marks.Marks) return Boolean
   is
      Object : Value;
   begin
      return Dasyure_Storage.Get_Object (Config, ID, Object)
        and then Is_New_Reply (Object, Reader, Lead, ID, Marks);
   end Is_New_Reply;

   procedure Collect
     (Config   : Dasyure_Server_Config.Server_Config;
      Reader   : String;
      Marks    : Dasyure_Forum_Marks.Marks;
      Shown    : not null access function (Object : Value) return Boolean;
      Next     : not null access procedure
        (Limit   : Positive;
         Entries : out Entry_Vectors.Vector;
         More    : out Boolean);
      Items    : out Discussion_Vectors.Vector;
      Has_More : out Boolean;
      Answered : Boolean := False)
   is
      Latest  : constant Long_Long_Integer :=
        Unix_Time (Ada.Calendar.Clock) + Clock_Error;
      Leads   : Lead_Maps.Map;
      On_Page : ID_Sets.Set;
      Scanned : Natural := 0;

      procedure Add (Lead : String; Boosted_By : Unbounded_String) is
         Row     : Discussion :=
           (Lead       => To_Unbounded_String (Lead),
            Boosted_By => Boosted_By,
            others     => <>);
         Last_At : Long_Long_Integer := 0;

         function Is_Own return Boolean is
            Object : Value;
         begin
            return Dasyure_Storage.Get_Object (Config, Lead, Object)
              and then ID_In (Field (Object, "attributedTo")) = Reader;
         end Is_Own;

         procedure Count (ID : String; Object : Value) is
            Date : constant Long_Long_Integer := Published (Object);
            --  A date in the future is not believed.
            At_Time : constant Long_Long_Integer :=
              (if Date > Latest then 0 else Date);
         begin
            if Row.Replies < Max_Shown_Replies then
               Row.Replies := Row.Replies + 1;
            else
               Row.More := True;
            end if;
            if Row.New_Count < Max_Shown_Replies
              and then Is_New_Reply (Object, Reader, Lead, ID, Marks)
            then
               Row.New_Count := Row.New_Count + 1;
            end if;
            if At_Time >= Last_At then
               Last_At := At_Time;
               Row.Last_Reply := To_Unbounded_String (ID);
            end if;
         end Count;
      begin
         Walk (Config, Lead, Shown, Count'Access);
         if not Answered or else Row.Replies > 0 or else Is_Own then
            Items.Append (Row);
         end if;
      end Add;
   begin
      Items.Clear;
      Has_More := True;
      loop
         declare
            Window  : constant Natural :=
              Next_Window (Natural (Items.Length), Scanned);
            Entries : Entry_Vectors.Vector;
         begin
            exit when Window = 0;
            Next (Window, Entries, Has_More);
            Scanned := Scanned + Window;
            for Item of Entries loop
               declare
                  Lead : constant String :=
                    Lead_Of (Config, To_String (Item.URI), Shown, Leads);
               begin
                  if Lead /= "" and then not On_Page.Contains (Lead) then
                     On_Page.Include (Lead);
                     Add (Lead,
                          (if Item.URI = Lead then Item.Boosted_By
                           else Null_Unbounded_String));
                  end if;
               end;
            end loop;
            exit when not Has_More;
         end;
      end loop;
   end Collect;
end Dasyure_Forum;
