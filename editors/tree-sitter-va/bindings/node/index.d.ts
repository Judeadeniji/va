type BaseNode = {
  type: string;
  named: boolean;
};

type ChildNode = {
  multiple: boolean;
  required: boolean;
  types: BaseNode[];
};

type NodeInfo = BaseNode & {
  fields?: { [name: string]: ChildNode };
  children?: ChildNode;
  subtypes?: BaseNode[];
};

declare const language: {
  name: "va";
  language: unknown;
  nodeTypeInfo?: NodeInfo[];
};

export = language;
