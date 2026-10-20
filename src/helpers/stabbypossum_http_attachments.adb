package body Stabbypossum_HTTP_Attachments is
   use Ada.Strings.Unbounded;
   procedure Add (Items : in out List; Name, Filename, Content_Type, Local_Path : String) is
   begin
      Items.Values.Append (Element'(To_Unbounded_String (Name), To_Unbounded_String (Filename),
        To_Unbounded_String (Content_Type), To_Unbounded_String (Local_Path)));
   end Add;
   function Count (Items : List) return Natural is (Natural (Items.Values.Length));
   function Get (Items : List; Index : Positive) return Element is (Items.Values.Element (Index));
   function Find (Items : List; Name : String) return Element is
   begin
      for Item of Items.Values loop
         if Content_Id (Item) = Name or else Content_Id (Item) = "<" & Name & ">" then
            return Item;
         end if;
      end loop;
      return (others => Null_Unbounded_String);
   end Find;
   function Content_Id (Item : Element) return String is (To_String (Item.Name));
   function Filename (Item : Element) return String is (To_String (Item.Filename));
   function Content_Type (Item : Element) return String is (To_String (Item.Media_Type));
   function Local_Filename (Item : Element) return String is (To_String (Item.Local_Path));
end Stabbypossum_HTTP_Attachments;
