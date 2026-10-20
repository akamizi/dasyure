with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
package Stabbypossum_HTTP_Attachments is
   -- The request owns temporary files; this list only carries metadata.
   type Element is private;
   type List is private;
   procedure Add (Items : in out List; Name, Filename, Content_Type, Local_Path : String);
   function Count (Items : List) return Natural;
   function Get (Items : List; Index : Positive) return Element;
   -- First matching form field; missing fields have empty metadata.
   -- Accept the old angle-bracket Content-Id representation as well.
   function Find (Items : List; Name : String) return Element;
   function Content_Id (Item : Element) return String;
   function Filename (Item : Element) return String;
   function Content_Type (Item : Element) return String;
   function Local_Filename (Item : Element) return String;
private
   type Element is record
      Name, Filename, Media_Type, Local_Path : Ada.Strings.Unbounded.Unbounded_String;
   end record;
   package Elements is new Ada.Containers.Vectors (Positive, Element);
   type List is record
      Values : Elements.Vector;
   end record;
end Stabbypossum_HTTP_Attachments;
